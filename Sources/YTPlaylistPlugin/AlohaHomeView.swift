import SwiftUI
import UIKit
import PhotosUI
import Combine
import GnoixPluginKit

// MARK: - Home view (1.0.9, Yingxia UI spec §1/§2)
//
// ScrollView + LazyVStack under a NavigationStack, with the
// search box as `.searchable` (not an in-page text field). The
// sections come from `MusicHomeSections.sections(...)` in render
// order: continue-playing card, liked songs, liked collections,
// my playlists, downloads (only with downloads), browse shelves,
// recent plays, or the empty state when there is nothing at all.
// The YouTube / Spotify paste box is gone from the page: importing
// an external playlist is one row at the top that opens a sheet.
// All user-visible strings go through `L.string(_:)` (plugin
// bundle, zh-Hans + en); no hardcoded Chinese-only UI.

@MainActor
final class AlohaViewModel: ObservableObject {
    let context: GnoixModuleContext
    private let client = InnerTubeClient()
    private let spotifyClient = SpotifyClient()
    private let store: PlaylistStore
    /// Liked songs and collections (favorites.json, same directory
    /// as the playlists file). The same store is handed to the
    /// player, so Now Playing can like the current track.
    private let favoritesStore: FavoritesStore
    @Published var favorites = Favorites()
    /// A collection pushed from "Go to Album" (a track row's
    /// context menu) or an artist page: the root list owns the
    /// navigation destination, any pushed page can set it.
    @Published var albumDestination: MusicCollection?
    /// An artist name pushed from "View Artist": the artist page
    /// looks the artist up itself.
    @Published var artistDestination: String?
    /// A track pushed from Now Playing's "more" menu
    /// ("Add to Playlist"): the root view presents the
    /// add-to-playlist sheet for it.
    @Published var addToPlaylistTrack: PlaylistTrack?
    let settingsStore: PluginSettingsStore
    let subscription: CloudMusicSubscription
    let lxSources: LXSourceLibraryStore
    /// Imported music extensions (Phase 4), source health, and
    /// playback history: the same stores the player and the
    /// settings page use, so an extension toggled in settings
    /// reaches the resolver without a restart.
    let extSources: ExtLibraryStore
    let healthStore: SourceHealthStore
    let historyStore: PlaybackHistoryStore
    let lyricsStore: LyricsStore
    /// Downloaded tracks (1.0.9, model layer): the home page used
    /// to read `hasDownloads` for its entry row; since 1.0.83 the
    /// entry row always shows (audit item 11) and the home no
    /// longer gates on it. The downloads page reads the tracks.
    /// Created here so the home and downloads pages share one store.
    let downloadsStore: DownloadsStore
    /// Browse shelves (1.0.74): the module-shared `MusicBrowseModel`
    /// (Yingxia `Store.musicBrowse`, `App/Store.swift:17`) — the
    /// shelves live here, not in the view's `@State`, so a tab
    /// switch, a scroll-away or a search-and-clear no longer drops
    /// them and re-fetches. The home page and the full browse page
    /// share this one model.
    let browseModel = MusicBrowseModel()
    /// Recent searches (1.0.9): home chips + search page share it.
    let recentSearches = RecentSearches()
    let player: PlayerViewModel

    /// Colour-theme forwarding (1.0.35): the theme lives in the
    /// shared settings store, but the home, the pushed pages and
    /// the root view observe this view model, not the store — so
    /// a theme pick never redrew them (Jack 2026-12-08 14:44
    /// HST: picking a theme changed nothing on the home page).
    /// Forward the store's changes so every observer redraws.
    private var cancellables = Set<AnyCancellable>()

    @Published var urlText = ""
    @Published var isAdding = false
    @Published var errorKey: String?
    @Published var playlists: [SavedPlaylist] = []
    @Published var refreshingPlaylistId: String?
    /// Bumped whenever a playlist's picture file changes under
    /// the views (a collage made, a photo chosen or removed):
    /// `PlaylistArtwork` redraws on it, so a cover that lands
    /// after its row is already on screen still appears.
    @Published var artworkRevision = 0
    /// Collages already attempted this launch, by list + the
    /// covers they would be made from: a list whose covers
    /// cannot be fetched is not retried on every reload, but a
    /// refresh that changes its first songs tries again.
    private var collageAttempted: Set<String> = []
    private var collageBackfillRunning = false
    /// Recently played tracks (Phase 4), newest first, at most 20
    /// (the home list's cap). Reloaded whenever the player
    /// records a position.
    @Published var recentHistory: [PlaybackHistoryEntry] = []
    /// How many history entries there are in total (the store
    /// caps at 50): the home "See All" row shows only past 20
    /// (Yingxia `MusicHome`, App/MusicView.swift:417 —
    /// `library.history.count > 20`), so the home list's own
    /// 20-entry cap cannot answer it.
    @Published var historyTotalCount = 0
    /// Where listening stopped: the whole saved queue (1.0.41,
    /// Yingxia `MusicLibrary.resumePoint`). Loaded with the
    /// history, so the continue card shows the queue that was
    /// playing — not just the one track that stopped.
    @Published var resumePoint: PlaybackResumePoint?
    /// Whether a track is current (1.0.117): the only player
    /// fact the home reads through this view model — the
    /// Continue card hides while a track is current
    /// (`resumablePoint`). Publishing this Bool, and only when
    /// it flips, replaces forwarding every track change as a
    /// whole-model `objectWillChange`: switching songs while
    /// one is already current no longer recomputes the home.
    /// Yingxia reads the track per property
    /// (`App/MusicView.swift:433`); this is the narrowest form
    /// the ObservableObject architecture allows.
    @Published private(set) var hasCurrentTrack = false

    init(context: GnoixModuleContext, settingsStore: PluginSettingsStore, subscription: CloudMusicSubscription, lxSources: LXSourceLibraryStore, extSources: ExtLibraryStore, healthStore: SourceHealthStore, historyStore: PlaybackHistoryStore, lyricsStore: LyricsStore) {
        self.context = context
        self.settingsStore = settingsStore
        self.subscription = subscription
        self.lxSources = lxSources
        self.extSources = extSources
        self.healthStore = healthStore
        self.historyStore = historyStore
        self.lyricsStore = lyricsStore
        self.store = PlaylistStore(directory: context.storage.dataDirectory)
        self.favoritesStore = FavoritesStore(directory: context.storage.dataDirectory)
        self.downloadsStore = DownloadsStore(directory: context.storage.dataDirectory.appendingPathComponent("Downloads"))
        // Typed intermediate: the nine-argument init plus a
        // trailing closure in one expression is the same shape
        // that made the compiler give up on `homeSections`
        // (Build #263, 1.0.42).
        let log: (String) -> Void = { message in
            context.logger.log(message, level: .info, tag: "AlohaPlugin")
        }
        self.player = PlayerViewModel(settingsStore: settingsStore, subscription: subscription, lxSources: lxSources, favoritesStore: favoritesStore, extSources: extSources, historyStore: historyStore, healthStore: healthStore, lyricsStore: lyricsStore, downloadsStore: downloadsStore, log: log)
        // The player's own like toggle (Now Playing's menu) reloads
        // this view model's published favorites list.
        player.onFavoritesChanged = { [weak self] in
            Task { await self?.reloadFavorites() }
        }
        player.onHistoryChanged = { [weak self] in
            Task { await self?.reloadHistory() }
        }
        // Now Playing's "more" menu (1.0.9): view artist / album
        // need the home navigation, so the player calls back
        // here. The cover is dismissed first; the destination is
        // set underneath and pushes once it lifts. Add to
        // Playlist needs no hook since 1.0.114: the menu holds
        // Yingxia's submenu itself (`MusicPlaylistMenu`), as the
        // cached page's menu does.
        player.onViewArtist = { [weak self] name in
            guard let self else { return }
            self.player.nowPlayingPresented = false
            self.artistDestination = name
        }
        player.onViewAlbum = { [weak self] track in
            guard let self else { return }
            self.player.nowPlayingPresented = false
            Task { await self.openAlbum(for: track) }
        }
        Task { await reload() }
        Task { await reloadFavorites() }
        Task { await reloadHistory() }
        // Forward the settings store's changes (1.0.35): the
        // theme (and every other setting) lives there, while
        // the views observe this view model — without this, a
        // theme pick redraws the picker page only, never the
        // home or the pushed pages.
        // (1.0.122) `$settings`, not `objectWillChange`: the
        // latter fires in the @Published willSet, before the
        // new theme is stored, so a redraw it triggers can
        // still read the previous palette and nothing
        // invalidates the page again until navigation — the
        // same lag the player fixed in 1.0.69.
        settingsStore.$settings.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &cancellables)
        // Forward the player's current track (1.0.36): the
        // continue-playing card shows only while there is no
        // current track — `resumablePoint` guards on it, as
        // Yingxia's `resumable = store.music.track == nil ?
        // library.resumePoint : nil` — but the home observes
        // this view model, not the player, so without this a
        // track starting (or the mini bar closing) never
        // redraws the home and the card stays visible while
        // playing. Only the track is forwarded, not the whole
        // player: its progress ticks must not redraw the home.
        // (1.0.45) The old `player.$currentTrack` Combine
        // bridge is gone with `@Published`: the player now
        // calls `onCurrentTrackChanged` from `currentTrack`'s
        // `didSet` instead (see `PlayerViewModel`).
        player.onCurrentTrackChanged = { [weak self] in
            guard let self else { return }
            let has = self.player.currentTrack != nil
            if has != self.hasCurrentTrack { self.hasCurrentTrack = has }
        }
        // Forward recent-search changes (1.0.40): the home
        // chips and the search page read
        // `recentSearches.queries`, but both observe this
        // view model, not the store — the same gap as the
        // 1.0.35 theme and 1.0.36 continue-card fixes. Without
        // this, 清空 clears the data (the chips come back
        // empty after a restart) but never redraws the home,
        // so the chips stay on screen (Jack 2026-12-08
        // 16:01 HST: 清空键没有作用). Yingxia's Clear sets
        // view state (`historyData = Data()`, MusicView
        // `recentSearches`), so its view redraws; here the
        // forwarding is the equivalent.
        recentSearches.objectWillChange.sink { [weak self] in
            self?.objectWillChange.send()
        }.store(in: &cancellables)
        // Refresh the channel subscription in the background (the
        // bundled snapshot covers the offline case).
        Task { await subscription.refresh() }
        // Warm the LX source sessions in the background, so imported
        // sources can resolve from the first track — then check
        // once for script updates, also in the background (the
        // check downloads; it never blocks this init or playback).
        Task {
            await lxSources.refresh()
            await lxSources.startupUpdateCheck()
        }
    }

    func reload() async {
        playlists = await store.loadAll()
        // Lists imported before collage covers existed (or
        // whose covers could not be fetched then) get theirs
        // now, in the background — one at a time, each row
        // redrawn as its cover lands.
        Task { await backfillCollages() }
    }

    /// Make one list's collage cover if it needs one (1.0.112,
    /// Jack: YouTube / Spotify imports wear their first four
    /// songs' covers composed into one). A chosen photo and a
    /// removed picture are never touched — that rule lives in
    /// `MusicPlaylistArtwork.ensureCollage`.
    func ensureCollage(for playlist: SavedPlaylist) async {
        if await MusicPlaylistArtwork.ensureCollage(for: playlist, directory: context.storage.dataDirectory) {
            artworkRevision += 1
        }
    }

    private func backfillCollages() async {
        guard !collageBackfillRunning else { return }
        collageBackfillRunning = true
        defer { collageBackfillRunning = false }
        for playlist in playlists where PlaylistCollage.isCandidate(playlist) {
            let attempt = playlist.playlistId + "#" + PlaylistCollage.fingerprint(
                urls: PlaylistCollage.coverURLs(tracks: playlist.tracks))
            guard collageAttempted.insert(attempt).inserted else { continue }
            await ensureCollage(for: playlist)
        }
    }

    func reloadFavorites() async {
        favorites = await favoritesStore.load()
    }

    /// Reload the published recent list from the history store.
    /// The whole list is read (the store caps at 50) so the total
    /// count is known for the home "See All" row; the published
    /// home list itself stays capped at 20.
    ///
    /// (1.0.87) Only publishes when something actually changed:
    /// the 0.5 s playback tick saves a resume point every 5 s of
    /// progress, and every save used to rewrite all three
    /// `@Published` values here, so the home body recomputed
    /// every 5 s of playback even when nothing moved. The 5 s
    /// save cadence is unchanged — only the pointless
    /// republication is gone.
    ///
    /// (1.0.115) The 1.0.87 guard compared the whole resume
    /// point, whose `position` (and `savedAt`) change on every
    /// 5 s save, so it never actually held during playback and
    /// the home still recomputed every 5 s (Jack 2026-12-11:
    /// shelves refreshing/disappearing around playback). A
    /// point that differs only in position/savedAt while a
    /// track is current now publishes nothing — the card that
    /// reads the point is hidden then anyway
    /// (`resumablePoint` guards on `currentTrack == nil`), and
    /// the save on stop/close reloads with no current track
    /// and publishes the fresh position. A history reorder
    /// (first `.playing`) still publishes through the list
    /// comparison. Aloha adaptation, stated: Yingxia has no
    /// such guard — it observes per property
    /// (`App/MusicView.swift:433` reads `library.resumePoint`
    /// directly), so a position-only save never recomputes its
    /// home; this guard is the cost of Aloha's forwarded
    /// whole-model observation.
    func reloadHistory() async {
        let all = await historyStore.recent(limit: PlaybackHistoryStore.maxEntries)
        let newTotal = all.count
        let newRecent = Array(all.prefix(20))
        let newPoint = await historyStore.resumePoint()
        let listChanged = newTotal != historyTotalCount || newRecent != recentHistory
        let pointChanged = !Self.samePoint(newPoint, resumePoint)
        if !listChanged && !pointChanged {
            // Only the saved position moved. While a track is
            // current the point is not on screen; publishing it
            // would recompute the whole home for nothing.
            if player.currentTrack != nil { return }
            if newPoint == resumePoint { return }
        }
        historyTotalCount = newTotal
        recentHistory = newRecent
        resumePoint = newPoint
    }

    /// Two resume points are the same point when everything but
    /// the saved position and its stamp matches.
    private static func samePoint(_ a: PlaybackResumePoint?, _ b: PlaybackResumePoint?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?):
            return a.tracks == b.tracks
                && a.currentIndex == b.currentIndex
                && a.isShuffling == b.isShuffling
                && a.order == b.order
                && a.source == b.source
                && a.collection == b.collection
        default: return false
        }
    }

    /// The full recent list (for the "view all" page), newest first.
    func loadAllHistory() async -> [PlaybackHistoryEntry] {
        await historyStore.recent(limit: PlaybackHistoryStore.maxEntries)
    }

    /// The resumable point for the continue-playing card:
    /// Yingxia `resumable = store.music.track == nil ?
    /// library.resumePoint : nil` (`App/MusicView.swift:433`,
    /// HEAD 1e1ac37) — the whole saved queue, only while nothing
    /// is playing. Whether the point is a real resume point lives
    /// on the point itself (`PlaybackResumePoint.isResumable`,
    /// `PlaybackHistory.swift:118`): it is just
    /// `currentTrack != nil` — the saved queue has a current
    /// track — with no position gate, exactly as Yingxia decides
    /// it. (1.0.98 G17: the old comment claimed a "past 10 s, not
    /// within the last 10 s" rule — there is none. The position
    /// rules live in `PlaybackHistoryStore.resumePosition(for:)`,
    /// a per-track resume position, not the card's visibility.)
    /// The card still hides while playing and returns when the
    /// mini bar closes (1.0.36 behaviour, kept).
    var resumablePoint: PlaybackResumePoint? {
        guard player.currentTrack == nil else { return nil }
        guard let point = resumePoint, point.isResumable else { return nil }
        return point
    }

    /// Play one recently played track (an ephemeral one-track
    /// playlist, never saved). Resume picks up where the track
    /// last stopped, when the setting is on. A collection entry
    /// has no track — its row is a link to the collection page,
    /// not a play action (Yingxia `MusicCollectionRow`,
    /// `MusicView.swift:820`), so this is a no-op for it.
    func playHistoryEntry(_ entry: PlaybackHistoryEntry) {
        guard let track = entry.track else { return }
        let playlist = SavedPlaylist(
            playlistId: "history",
            title: L.string("history.title"),
            sourceInput: "",
            isComplete: true,
            tracks: [track],
            source: track.source
        )
        player.play(playlist: playlist, at: 0)
    }

    /// Delete one history entry. The history store has no
    /// per-entry delete, so this rebuilds the list from the
    /// remaining entries (clear, then re-record in order — the
    /// positions survive, the played-at stamps are refreshed).
    /// Entries are matched by `id` (collection id, else track
    /// key), and re-recorded by kind: a collection entry goes
    /// back as a collection, a track entry as a track.
    func deleteHistoryEntry(_ entry: PlaybackHistoryEntry) async {
        let id = entry.id
        let remaining = await historyStore.recent(limit: PlaybackHistoryStore.maxEntries)
            .filter { $0.id != id }
        do {
            try await historyStore.clear()
            for item in remaining.reversed() {
                if let collection = item.collection {
                    try await historyStore.record(collection: collection)
                } else if let savedPlaylistID = item.savedPlaylistID {
                    // (1.0.54, Task H) Re-record only while the list
                    // still exists — a deleted list's entry is
                    // pruned here instead of lingering.
                    if playlists.contains(where: { $0.playlistId == savedPlaylistID }) {
                        try await historyStore.record(savedPlaylistID: savedPlaylistID)
                    }
                } else if let track = item.track {
                    try await historyStore.record(track: track, position: item.lastPositionSeconds)
                }
            }
        } catch {
            context.logger.log("Delete history entry failed: \(error.localizedDescription)", level: .warn, tag: "AlohaPlugin")
        }
        await reloadHistory()
    }

    /// Clear all recent plays.
    func clearHistory() async {
        try? await historyStore.clear()
        await reloadHistory()
    }

    /// Like or unlike a track, then refresh the published list so
    /// the Favorites page and the heart states update.
    func toggleLike(track: PlaylistTrack) async {
        if let updated = try? await favoritesStore.toggle(track: track) {
            favorites = updated.0
            await player.refreshLikedState()
        }
    }

    /// Whether a track is liked (for the row heart / menu label).
    func isLiked(track: PlaylistTrack) async -> Bool {
        await favoritesStore.isLiked(track: track)
    }

    /// Like or unlike a collection, then refresh the published list.
    func toggleLike(collection: MusicCollection) async {
        if let updated = try? await favoritesStore.toggle(collection: collection) {
            favorites = updated.0
        }
    }

    /// Whether a collection is liked.
    func isLiked(collection: MusicCollection) async -> Bool {
        await favoritesStore.isLiked(collection: collection)
    }

    /// Synchronous liked check against the published list (for row
    /// menus — the async store read would need a Task per row).
    func isLikedSync(track: PlaylistTrack) -> Bool {
        favorites.tracks.contains { FavoritesStore.trackKey($0) == FavoritesStore.trackKey(track) }
    }

    /// Synchronous liked check for a collection.
    func isLikedSync(collection: MusicCollection) -> Bool {
        favorites.collections.contains { $0.id == collection.id }
    }

    /// Like or unlike an artist, then refresh the published list
    /// (1.0.107, Yingxia #5389: `Favorites.toggle(artist:)`,
    /// `Sources/TVCore/Favorites.swift:482-487`).
    func toggleLike(artist: MusicLikedArtist) async {
        if let updated = try? await favoritesStore.toggle(artist: artist) {
            favorites = updated.0
        }
    }

    /// Synchronous liked check for an artist, however the name is
    /// spelled (Yingxia `Favorites.contains(artist:)`,
    /// `Sources/TVCore/Favorites.swift:476-479`).
    func isLikedSync(artist name: String) -> Bool {
        let id = MusicLikedArtist.key(name)
        return favorites.artists.contains { $0.id == id }
    }

    /// A liked artist's picture, once their page has found one
    /// (Yingxia `Favorites.setArtwork(_:forArtist:)`,
    /// `Sources/TVCore/Favorites.swift:490-496`).
    func setArtistArtwork(_ artwork: URL, forArtist name: String) async {
        if let updated = try? await favoritesStore.setArtwork(artwork, forArtist: name) {
            favorites = updated
        }
    }

    /// "Go to Album" for a sourced track: the album from an ID the
    /// track carries, else the first catalog whose album search
    /// lists it. Sets the navigation destination; a no-op when
    /// there is nothing to look for.
    func openAlbum(for track: PlaylistTrack) async {
        let sources: [any MusicCollectionSource] = [QQMusicCatalog(), NeteaseMusicCatalog()]
        if let album = await MusicAlbumLookup.find(track, in: sources) {
            albumDestination = album
        }
    }

    /// Play the liked songs as an ephemeral playlist (never saved).
    func playFavorites(from index: Int) {
        guard !favorites.tracks.isEmpty else { return }
        let playlist = SavedPlaylist(
            playlistId: "favorites",
            title: L.string("home.likedSongs"),
            sourceInput: "",
            isComplete: true,
            tracks: favorites.tracks,
            source: favorites.tracks.first?.source
        )
        player.play(playlist: playlist, at: index)
    }

    /// Create a playlist from songs (G5, G12, Yingxia
    /// `MusicPlaylists.create`, `Sources/TVCore/MusicPlaylists.swift:92-100`,
    /// HEAD 1e1ac37): the songs are deduplicated by their identity, a
    /// blank name takes the fallback, and a taken fallback is numbered
    /// ("Untitled Playlist 2", "Untitled Playlist 3", …). A local list
    /// with no upstream, so it never syncs — its id carries the `local-`
    /// prefix, which the sync guards below recognise. Returns the list
    /// created, or nil when saving it failed. The name is asked for by
    /// the root prompt (`MusicPlaylistPrompt`), so this method never
    /// invents one: it only falls back when the prompt leaves it blank.
    /// Replaces the old one-song `createPlaylist(name:)` and the
    /// `saveSourcedPlaylist(title:tracks:)` that made a list at once
    /// without asking; both callers now go through the prompt.
    @discardableResult
    func createPlaylist(name: String, fallback: String, tracks: [PlaylistTrack]) async -> SavedPlaylist? {
        var title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty { title = unusedName(fallback) }
        let unique = dedupTracks(tracks)
        let playlist = SavedPlaylist(
            playlistId: "local-\(UUID().uuidString)",
            title: title,
            sourceInput: "",
            isComplete: true,
            tracks: unique,
            source: unique.first?.source
        )
        do {
            playlists = try await store.add(playlist)
            return playlist
        } catch {
            context.logger.log("Create playlist failed: \(error.localizedDescription)", level: .warn, tag: "AlohaPlugin")
            return nil
        }
    }

    /// The first free name for a list (Yingxia `MusicPlaylists.unused`,
    /// `Sources/TVCore/MusicPlaylists.swift:76-90`, HEAD 1e1ac37): the
    /// fallback itself when it is free, else the fallback numbered from 2.
    /// Shared with the import save, which names its list the same way
    /// Yingxia's save does (through `create`).
    func unusedName(_ fallback: String) -> String {
        var name = fallback
        var number = 2
        while playlists.contains(where: { $0.displayTitle == name }) {
            name = "\(fallback) \(number)"
            number += 1
        }
        return name
    }

    /// Songs with no duplicates (Yingxia `MusicPlaylists.create`,
    /// `MusicPlaylists.swift:92-100`): the same song added twice
    /// appears once, in the order it first appeared. Shared with
    /// the import save, which deduplicates the same way Yingxia's
    /// save does (through `create`).
    func dedupTracks(_ tracks: [PlaylistTrack]) -> [PlaylistTrack] {
        var seen: Set<String> = []
        return tracks.filter { track in
            let key = "\(track.videoId)#\(track.effectiveSource.rawValue)"
            return seen.insert(key).inserted
        }
    }

    /// Remove one track from a saved playlist (Yingxia
    /// `MusicTrackRow` menu "Remove from Playlist",
    /// App/MusicView.swift:553-556). The playing queue is left
    /// alone, as Yingxia's remove only touches the list.
    func removeTrack(_ track: PlaylistTrack, from playlist: SavedPlaylist) async {
        let updated = SavedPlaylist(
            playlistId: playlist.playlistId,
            title: playlist.title,
            customTitle: playlist.customTitle,
            sourceInput: playlist.sourceInput,
            declaredTotalCount: playlist.declaredTotalCount,
            isComplete: playlist.isComplete,
            tracks: playlist.tracks.filter { !($0.videoId == track.videoId && $0.effectiveSource == track.effectiveSource) },
            savedDate: playlist.savedDate,
            lastSyncAt: playlist.lastSyncAt,
            source: playlist.source
        )
        do {
            playlists = try await store.update(updated)
        } catch {
            context.logger.log("Remove track from playlist failed: \(error.localizedDescription)", level: .warn, tag: "AlohaPlugin")
        }
    }

    /// Append one track to a saved playlist (the search row's
    /// "Add to playlist"). A track already in the list is a
    /// no-op success. Returns false when the save failed.
    @discardableResult
    func addTrack(_ track: PlaylistTrack, to playlist: SavedPlaylist) async -> Bool {
        guard !playlist.tracks.contains(where: {
            $0.videoId == track.videoId && $0.effectiveSource == track.effectiveSource
        }) else { return true }
        let updated = SavedPlaylist(
            playlistId: playlist.playlistId,
            title: playlist.title,
            customTitle: playlist.customTitle,
            sourceInput: playlist.sourceInput,
            declaredTotalCount: playlist.declaredTotalCount,
            isComplete: playlist.isComplete,
            tracks: playlist.tracks + [track],
            savedDate: playlist.savedDate,
            lastSyncAt: playlist.lastSyncAt,
            source: playlist.source
        )
        do {
            playlists = try await store.update(updated)
            return true
        } catch {
            context.logger.log("Add track to playlist failed: \(error.localizedDescription)", level: .warn, tag: "AlohaPlugin")
            return false
        }
    }

    func pasteFromClipboard() {
        if let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            urlText = text
        }
    }

    /// Parse the pasted link, fetch the whole playlist and save it.
    /// YouTube lists are read through InnerTube; Spotify lists
    /// through the embed-token path (their tracks play by YouTube
    /// matching — see SpotifyClient).
    func addPlaylist() async {
        let input = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else {
            errorKey = "playlist.error.invalidInput"
            return
        }
        guard let parsed = PlaylistURLParser.parse(input: input) else {
            errorKey = "playlist.error.invalidInput"
            return
        }
        guard context.network.isConnected else {
            errorKey = "playlist.error.network"
            return
        }
        isAdding = true
        errorKey = nil
        defer { isAdding = false }
        do {
            // PlaylistURLParser only ever yields .youtube or .spotify
            // (it parses YouTube / Spotify links only), so this branch
            // is exhaustive by construction.
            let playlist: SavedPlaylist
            if parsed.source == .spotify {
                playlist = try await spotifyClient.fetchPlaylist(playlistId: parsed.id, sourceInput: input)
            } else {
                playlist = try await client.fetchPlaylist(playlistId: parsed.id, sourceInput: input)
            }
            playlists = try await store.add(playlist)
            // The collage cover (1.0.112), made in the background
            // so the import is done when the list is saved; the
            // row redraws when the cover lands. Re-importing a
            // list with a chosen photo keeps the photo.
            Task { await ensureCollage(for: playlist) }
            urlText = ""
            context.logger.log(
                "Added playlist \(playlist.playlistId): \(playlist.tracks.count) tracks",
                level: .info, tag: "AlohaPlugin")
        } catch let error as PlaylistError {
            errorKey = error.localizationKey
            context.logger.log("Add playlist failed: \(error.localizedDescription)", level: .warn, tag: "AlohaPlugin")
        } catch {
            errorKey = "playlist.error.network"
            context.logger.log("Add playlist failed: \(error.localizedDescription)", level: .warn, tag: "AlohaPlugin")
        }
    }

    /// Re-fetch a saved playlist (its track list may have changed).
    /// Manual refresh always forces it and shows errors.
    func refresh(_ playlist: SavedPlaylist) async {
        await syncPlaylist(playlist, manual: true)
    }

    /// Background auto-sync: re-fetch a playlist when its last sync
    /// is older than the interval from settings (nil = manual only).
    /// Sourced playlists (QQ / NetEase / Kuwo / Migu) never sync:
    /// there is no upstream list to re-fetch. Silent on failure.
    func autoSyncIfNeeded(_ playlist: SavedPlaylist) async {
        // Local playlists (created with "New Playlist") have no
        // upstream list to re-fetch.
        guard !playlist.playlistId.hasPrefix("local-") else { return }
        guard playlist.effectiveSource == .youtube || playlist.effectiveSource == .spotify else { return }
        guard let interval = settingsStore.autoSyncInterval else { return }
        guard playlist.shouldAutoSync(interval: interval) else { return }
        await syncPlaylist(playlist, manual: false)
    }

    /// Auto-sync every saved playlist that is due (home appears).
    /// Sequential — one re-fetch at a time, no hammering upstream.
    func autoSyncAllIfNeeded() async {
        for playlist in playlists {
            await autoSyncIfNeeded(playlist)
        }
    }

    /// Re-fetch a playlist and merge it into the saved list
    /// (upstream order; new tracks appear, removed tracks drop).
    /// The playing queue follows the fresh list without interrupting
    /// the current track (see `PlayerViewModel.syncQueue`).
    /// Manual refresh shows errors as before; an automatic sync
    /// fails silently — it keeps the old list and only logs.
    private func syncPlaylist(_ playlist: SavedPlaylist, manual: Bool) async {
        // Local playlists (created with "New Playlist") have no
        // upstream list to re-fetch.
        guard !playlist.playlistId.hasPrefix("local-") else { return }
        // Sourced playlists have no upstream list to re-fetch.
        guard playlist.effectiveSource == .youtube || playlist.effectiveSource == .spotify else { return }
        guard context.network.isConnected else {
            if manual { errorKey = "playlist.error.network" }
            return
        }
        refreshingPlaylistId = playlist.playlistId
        defer { refreshingPlaylistId = nil }
        do {
            // The guard above already returns unless the source is
            // .youtube or .spotify, so this branch is exhaustive by
            // construction.
            let fresh: SavedPlaylist
            if playlist.effectiveSource == .spotify {
                fresh = try await spotifyClient.fetchPlaylist(playlistId: playlist.playlistId, sourceInput: playlist.sourceInput)
            } else {
                fresh = try await client.fetchPlaylist(playlistId: playlist.playlistId, sourceInput: playlist.sourceInput)
            }
            let merged = playlist.merged(with: fresh)
            playlists = try await store.update(merged)
            player.syncQueue(playlistId: playlist.playlistId, tracks: merged.tracks)
            // First songs changed upstream: the collage is
            // re-made from the new ones (a chosen photo is not).
            Task { await ensureCollage(for: merged) }
        } catch let error as PlaylistError {
            if manual {
                errorKey = error.localizationKey
            } else {
                context.logger.log("Auto-sync failed for \(playlist.playlistId): \(error.localizedDescription)", level: .warn, tag: "AlohaPlugin")
            }
        } catch {
            if manual {
                errorKey = "playlist.error.network"
            } else {
                context.logger.log("Auto-sync failed for \(playlist.playlistId): \(error.localizedDescription)", level: .warn, tag: "AlohaPlugin")
            }
        }
    }

    /// Delete one playlist (the shelf card's context menu).
    func delete(_ playlist: SavedPlaylist) {
        // Yingxia `MusicPlaylists.delete` (`MusicPlaylists.swift:142-145`, HEAD 1e1ac37): deleting
        // a playlist also removes its own photo (G1). `removeAll`, not `remove`: the
        // removed-picture memory goes too, so importing the list again gets its collage.
        MusicPlaylistArtwork.removeAll(id: playlist.playlistId, directory: context.storage.dataDirectory)
        Task {
            playlists = try await store.remove(playlistId: playlist.playlistId)
        }
    }

    /// Rename a saved playlist (the shelf / list context menu).
    /// A blank name is ignored; the rename survives refreshes
    /// because it is stored as `customTitle`, not by rewriting
    /// the upstream title.
    func rename(_ playlist: SavedPlaylist, to newTitle: String) {
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title != playlist.displayTitle else { return }
        Task {
            playlists = (try? await store.rename(playlistId: playlist.playlistId, newTitle: title)) ?? playlists
        }
    }

    /// The prompt state (G5, Yingxia `MusicPlaylistPromptHost`,
    /// `MusicPlaylistViews.swift:90-142`): the name prompt is kept
    /// in the view model so it can be asked from any page — the
    /// "Add to Playlist" menu, the sheet, the My Playlists button
    /// — and shown once, at the root of the window.
    @Published var playlistPrompt: MusicPlaylistPrompt?
}

// MARK: - Module root view
//
// Owns the view model (and therefore the PlayerViewModel) for the
// whole module. The mini player is NOT pinned here any more
// (1.0.12): the host renders its floating mini bar above the tab
// bar for the registered Now Playing provider (see
// AlohaModule's GnoixNowPlayingProviding conformance), so
// there is a single mini player on every tab — the 1.0.2 bug (bar
// inside the NavigationStack, vanishing on push) and the 1.0.9
// bug (bar vanishing on tab switch) are both gone by
// construction, because the bar no longer lives in any tab's
// view hierarchy. The full-screen covers live on the host
// presenter for the same reason.
/// Pair of size classes for the unfold watcher in
/// `AlohaRootView` (1.0.16).
private struct DuoSizeClasses: Equatable {
    var horizontal: UserInterfaceSizeClass?
    var vertical: UserInterfaceSizeClass?
}

struct AlohaRootView: View {
    /// The module-shared view model (1.0.10): this view only
    /// observes it, it never creates one — the host rebuilds
    /// this root view when tabs change, and a view model owned
    /// here died with the old root view, taking the mini player
    /// and the playback with it.
    @ObservedObject var viewModel: AlohaViewModel
    @StateObject private var language = LanguageRefresh()
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #if DEBUG
    /// `-qaMusicOwnPage` (Yingxia `App/MusicOwnQA.swift`, `App/MusicView.swift:49,148-155`,
    /// HEAD 1e1ac37): opens a server's or the local library's page.
    @State private var qaOwnPage = false
    #endif

    var body: some View {
        // The language identity lives on the home view only
        // (1.0.10): on the root view it destroyed the whole root
        // (and, before the shared view model, the player) on
        // every language change. Now only the home content
        // re-renders.
        // (1.0.87) Verified by grep: nothing in this repo posts
        // `.languageDidChange` — the host's `LanguageManager`
        // owns it (`Localization.swift:12-13`), so how often it
        // fires is unverifiable here and the mechanism is left
        // untouched; its frequency stays a host-side open
        // question, not a fix in this version.
        AlohaHomeView(viewModel: viewModel)
            .id(language.tick)
            // The colour theme (1.0.31, Yingxia ColorThemes):
            // the accent tints the home's controls and the mini
            // player (Classic included, 1.0.125 — Jack
            // 2026-12-11, overriding Yingxia's Classic system
            // accent). The canvas is NOT painted here any more
            // (1.0.35): a background behind the NavigationStack
            // is hidden by the stack's opaque background, so the
            // home showed no theme at all — each page paints its
            // own canvas inside the stack (`ThemeBackdrop`, as
            // Yingxia's `screenBackdrop`). The Now Playing skins
            // keep their own fixed looks and are not tinted.
            // Custom's colours are the same in light and dark, so
            // its appearance is forced (1.0.42): without this a
            // dark Custom canvas on a light-system phone was
            // unreadable — `customScheme` was computed but never
            // applied. Every other theme passes nil and follows
            // the system.
            .tint(viewModel.settingsStore.settings.themeAccent)
            .preferredColorScheme(viewModel.settingsStore.settings.customScheme)
            // (1.0.99) The playlist name prompt (G5, Yingxia
            // `MusicPlaylistPromptHost`, `MusicPlaylistViews.swift:90-142`):
            // asked once here, at the root of the window, whenever a
            // page sets `viewModel.playlistPrompt` — the menu, the
            // sheet, the My Playlists button.
            .musicPlaylistPrompts(viewModel: viewModel)
            #if DEBUG
            // (1.0.100) The own-libraries QA page (Area 5 G11,
            // Yingxia `App/MusicOwnQA.swift`, `App/MusicView.swift:148-155`,
            // HEAD 1e1ac37): `-qaMusicOwnPage` opens a server's or
            // the local library's page; `setUp()` adds the QA
            // server/folder at launch. DEBUG only.
            .navigationDestination(isPresented: $qaOwnPage) {
                MusicOwnQA.destination(viewModel: viewModel)
            }
            .task {
                await MusicOwnQA.setUp()
                if MusicOwnQA.page != nil { qaOwnPage = true }
            }
            #endif
            .sheet(item: $viewModel.addToPlaylistTrack) { track in
                AddToPlaylistSheet(track: track, viewModel: viewModel)
            }
            // In-tab strip is back (1.0.20): 1.0.19 removed it
            // and relied on the host's floating bar — but on
            // Jack's device the host bar never appeared at all
            // (2026-12-08 00:13 HST), so there was no mini
            // player and no way into Now Playing. The strip
            // observes the player itself and appears the moment
            // a track starts, exactly as in 1.0.15–1.0.18. The
            // host bar is deliberately off (the module's track
            // subject stays false), so there is no second bar.
            // The strip tap opens the player through the
            // host-root presenter (`NowPlayingPresenter`), so
            // the covers still get the host window — the 1.0.19
            // container fix is kept, only the entry point
            // changed.
            // (1.0.54) The root `.safeAreaInset` is gone: it never reached the pages'
            // safe area on device (1.0.53's last rows still slid under the bar), so
            // each page now carries its own strip inset (`alohaPlayerInset`, below).
            .onChange(of: DuoSizeClasses(horizontal: horizontalSizeClass, vertical: verticalSizeClass)) { now in
                // Yingxia RootView #3094 (1.0.16): unfolding Duo
                // moves the app to the inner display; UIKit can
                // keep the outer screen's orientation there until
                // a relaunch, so the inner screen stays locked
                // in landscape. Ask it to re-evaluate when the
                // size classes become regular/regular. 1.0.19:
                // Yingxia's real refresh — invalidate the whole
                // controller chain from the scene's key window
                // root (see LiveScene.swift) — not
                // `attemptRotationToDeviceOrientation()`, which
                // never fixed the lock. This lives here, on the
                // home screen where the unfold happens — 1.0.15
                // put the nudge inside the player, so it never
                // fired at unfold time.
                if now.horizontal == .regular && now.vertical == .regular {
                    DuoOrientationRefresh.refresh()
                }
            }
            .onAppear {
                Task { await viewModel.autoSyncAllIfNeeded() }
            }
    }
}

// MARK: - Home view

struct AlohaHomeView: View {
    /// Owned by AlohaRootView; this view only reads it.
    @ObservedObject var viewModel: AlohaViewModel
    /// The downloads store is observed directly so the downloads
    /// entry row appears as soon as the first download lands.
    @ObservedObject private var downloadsStore: DownloadsStore
    @State private var searchQuery = ""
    /// Bumped when Return is pressed in the search field: the
    /// embedded search view runs its submit search (remember,
    /// immediate run, direct-hit autoplay — Yingxia
    /// `.onSearchSubmit`, `MusicView.swift:98-101`). The field
    /// lives on this page, so the submit travels down as a token
    /// instead of a push.
    @State private var searchSubmitToken = 0
    /// The tap-to-play jump, and the blank page after it (Jack
    /// 2026-12-09 04:14 HST: tapping a song in the home bottom
    /// Recently Played pushed the content up ~115pt into blank
    /// and only a swipe brought it back; 04:18 HST added that
    /// it happens on both screens; 05:12 HST added the decisive
    /// fact — the upstream official release jumps exactly the
    /// same way and never goes blank, while Aloha goes blank
    /// directly and only occasionally does not, 05:14 HST).
    /// So the jump is not the bug — Yingxia jumps too — only
    /// the blank is. Code-confirmed mechanism: the tap sets
    /// `currentTrack`, which makes `resumablePoint` nil (it
    /// guards on `currentTrack == nil`) and drops the Continue
    /// card — the first section in the scrolling LazyVStack,
    /// ~95pt card + 20pt padding — out of the flow while the
    /// ScrollView keeps its numeric offset. Yingxia removes
    /// the card exactly the same way (`MusicView.swift:355,372`
    /// at the official release 36053c0) and has NO scroll
    /// compensation anywhere on the music path — no
    /// scrollPosition, no scrollTargetBehavior, no
    /// defaultScrollAnchor, no contentMargins
    /// (`MusicView.swift:93-95` is bare ScrollView +
    /// LazyVStack(spacing: 2)).
    /// (1.0.61/1.0.62) Two rounds chased the jump with a
    /// `.scrollPosition` anchor instead. 1.0.61's anchor never
    /// fired (the state was never assigned a non-nil value);
    /// 1.0.62 armed it from per-section frames, but the arming
    /// raced the layout — `onChange` and the preference
    /// delivery have no documented order, so the anchor
    /// sometimes pinned the already-jumped offset, and that is
    /// the blank (the runs that won the race are the
    /// "occasionally not blank" ones). (1.0.64) The anchor is
    /// gone entirely. The fix is the tap itself, Yingxia's way:
    /// `PlayerViewModel.play()` stages the track synchronously
    /// in the tap's transaction, so the card leaving and the
    /// mini bar appearing are one view update — Yingxia's
    /// `play(_ queue:)` sets `self.queue` synchronously in the
    /// tap (`MusicPlaybackSession.swift:900-932`, `:918/:924`)
    /// and the track is a computed property of the queue
    /// (`:57`); only the stream lookup runs later.
    /// (1.0.87) Re-checked against a fresh 36053c0 pull for the
    /// scroll-lock report (Jack 2026-12-09 20:50 HST): the whole
    /// `MusicView.swift` has no `scrollPosition`,
    /// `scrollTargetBehavior`, `defaultScrollAnchor` or
    /// `contentMargins` anywhere, and `MusicHome` is plain
    /// conditional sections — Yingxia has no scroll-offset
    /// stabilization to port when the Continue card leaves or
    /// sections merge. So no offset hack is added here: the
    /// height-change lock stays an open gap, stated plainly.
    /// What this version does remove is the churn around it —
    /// the failed-catalog re-fetch on every appearance, the
    /// cover re-downloads, and the pointless history
    /// republication every 5 s of playback.
    @State private var showSettings = false

    init(viewModel: AlohaViewModel) {
        self.viewModel = viewModel
        _downloadsStore = ObservedObject(wrappedValue: viewModel.downloadsStore)
    }

    /// The sections to render, in model order. `browseLoaded` is
    /// always true here: the shelves view owns its own loading /
    /// failure UI, so the section is rendered and the shelves
    /// decide what to show.
    private var homeSections: [HomeSection] {
        // Typed intermediates: one big call with seven member
        // accesses made the compiler give up type-checking this
        // property (Build #263, 1.0.42).
        let hasResume: Bool = viewModel.resumablePoint != nil
        let likedSongCount: Int = viewModel.favorites.tracks.count
        let likedCollectionCount: Int = viewModel.favorites.collections.count
        let likedArtistCount: Int = viewModel.favorites.artists.count
        let playlistCount: Int = viewModel.playlists.count
        let historyCount: Int = viewModel.recentHistory.count
        // (1.0.93) The listener's own servers and folders: the
        // home shows their rows only once set up in Settings
        // (Yingxia `MusicView.swift:451`, 65b207d).
        let own = MusicOwnModel.shared
        return MusicHomeSections.sections(
            hasResume: hasResume,
            likedSongCount: likedSongCount,
            likedCollectionCount: likedCollectionCount,
            likedArtistCount: likedArtistCount,
            playlistCount: playlistCount,
            historyCount: historyCount,
            browseLoaded: true,
            hasOwnServers: !own.servers.isEmpty,
            showsLocal: own.showsLocal,
            // (1.0.98 G5) The empty decision's real browse and
            // downloads state — Yingxia `MusicView.swift:437`:
            // the downloads *library* and the browse shelves'
            // settled state, not the always-rendered sections.
            // `browseLoaded` stays true: the `.browse` section
            // always renders, its view owns the loading /
            // failure UI.
            hasDownloads: !viewModel.downloadsStore.tracks.isEmpty,
            browseHasShelves: !viewModel.browseModel.sections.isEmpty,
            browseLoading: viewModel.browseModel.loading
        )
    }

    var body: some View {
        NavigationStack {
            // Yingxia has no search page: the Music page IS the
            // search page (`MusicView.swift:83` —
            // `.catalogSearchable` on the page itself; typing
            // live-searches, `MusicView.swift:90-97`). The field,
            // the title and the toolbar sit on this stack, above
            // the branch, so they never unmount: typing swaps the
            // home shelves for the search results inline, with
            // the field and the keyboard staying where they are.
            // Clearing the field swaps the shelves back in.
            Group {
                if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ScrollView {
                // Yingxia `MusicHome` (App/MusicView.swift:409):
                // the stack itself is tight
                // (`MusicLayout.rowSpacing` = 2, MusicView.swift:400-404)
                // and each section carries its own bottom padding
                // (20, the shelves 28) — not one even 20pt gap
                // between all sections.
                LazyVStack(alignment: .leading, spacing: 2) {
                    // (1.0.110) No import row at the top any more:
                    // Jack (2026-12-10 23:14 HST) — the own-import
                    // lives inside the import page now, and the
                    // toolbar carries the Import button (Yingxia
                    // `App/MusicView.swift:202-215`, HEAD 903fe33).
                    // Recent searches, only while the search field
                    // is empty AND in use — above the shelves, per
                    // spec §1. Yingxia `recentSearches`
                    // (`App/MusicView.swift:63-72`, HEAD 1e1ac37):
                    // shown while the field is empty and in use, so
                    // the chips hide again once the field is left.
                    // `WhileSearching` reads `isSearching` in a view
                    // inside the page, as Yingxia does (`:10-25`).
                    if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       !viewModel.recentSearches.queries.isEmpty {
                        WhileSearching { recentSearchChips }
                    }
                    // (1.0.135) The whole home is ONE child of
                    // this LazyVStack, Yingxia's construction:
                    // `MusicHome` is a single view inside the
                    // page stack (`App/MusicView.swift:76-77`
                    // LazyVStack, `content` returns `MusicHome`
                    // at `:295-297`, sections are conditional
                    // views inside it `:427-524`, HEAD
                    // 65973f8). The block spans the full
                    // content height, so it never unloads or
                    // re-materializes while the page shows —
                    // which is why Yingxia's lazy shelf strips
                    // never blank and never hitch. Aloha used
                    // to give each section its own lazy child:
                    // the ~700pt shelf block unloaded and
                    // rebuilt on tap-shrink (strips blank,
                    // 2026-12-11), and the eager-strip cure
                    // (1.0.121) built ~180 cards at once on
                    // scroll (the hitch Jack reported after
                    // it). Jack approved this restructure
                    // 2026-12-11 05:21 HST. Recent-search chips
                    // stay a sibling above, as in Yingxia
                    // (`recentSearches` beside `content`).
                    homeContent
                }
                // Yingxia `pageContainer` (App/GlassKit.swift:735):
                // `Layout.gutter` (16 on iOS) on all sides, content
                // at most `Layout.maxWidth` (1240).
                .padding(16)
                .frame(maxWidth: 1240)
                .frame(maxWidth: .infinity)
                    }
                    // The theme canvas (1.0.35, Yingxia
                    // `screenBackdrop`): painted on the ScrollView
                    // itself, inside the navigation stack, so it shows.
                    .background { ThemeBackdrop(settings: viewModel.settingsStore.settings) }
                    // (1.0.54) Yingxia `musicPlayerInset`: the home
                    // ScrollView branch carries its own strip inset
                    // (gap 0 — its `.padding(16)` is the gap).
                    .alohaPlayerInset(player: viewModel.player)
                } else {
                    // Searching: the search view, embedded — its
                    // own List carries the theme canvas.
                    MusicSearchView(viewModel: viewModel, query: $searchQuery, submitToken: $searchSubmitToken)
                }
            }
            .navigationTitle(L.string("plugin.title"))
            // The search field floats as a glass capsule under
            // the navigation bar while the page scrolls (Yingxia
            // `catalogSearchable`, App/GlassKit.swift: `placement:
            // .navigationBarDrawer(displayMode: .always)`); the
            // default placement scrolls away with the page. It
            // sits above the branch, so typing swaps the content
            // below it without moving the field or the keyboard.
            .searchable(text: $searchQuery, placement: .navigationBarDrawer(displayMode: .always), prompt: L.string("search.prompt"))
            // (1.0.87) The browse shelves load here, on the whole
            // page — Yingxia `App/MusicView.swift:266`:
            // `.task(id: search.query.isEmpty) { if
            // search.query.isEmpty { await
            // store.musicBrowse.load() } }` — so scrolling never
            // restarts the load and only search-and-clear does
            // (the `load()` itself is a no-op while fresh, and a
            // failed catalog sits out its five-minute backoff).
            // The old `.task` hung on the shelf view itself, so
            // every scroll-away, tab switch and search-and-clear
            // rebuilt it and re-asked the failed catalogs.
            .task(id: searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    await viewModel.browseModel.load()
                }
            }
            .onSubmit(of: .search) {
                searchSubmitToken += 1
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    styleMenu
                }
                // (1.0.110) Import Playlist in the bar, always
                // (Jack 2026-12-10 23:14 HST: the side bar was
                // missing it). Yingxia HEAD 903fe33
                // `App/MusicView.swift:202-215`: on iOS the Music
                // toolbar is a primaryAction group of Import
                // (`square.and.arrow.down`, opens the import
                // page) then Settings. Aloha keeps its style menu
                // first — Jack did not ask to drop it — so Import
                // sits between style and settings, immediately
                // before Settings as in Yingxia. The old
                // searching-only button that opened the
                // own-import sheet is gone with the home-top
                // import row: the own-import block lives inside
                // the import page.
                ToolbarItem(placement: .primaryAction) {
                    NavigationLink {
                        MusicPlaylistImportView(viewModel: viewModel)
                    } label: {
                        Label(L.string("music.import.title"), systemImage: "square.and.arrow.down")
                            .labelStyle(.iconOnly)
                            .glassCircleButton()
                    }
                    .accessibilityLabel(L.string("music.import.title"))
                    .accessibilityIdentifier("music.import")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showSettings = true
                    } label: {
                        Label(L.string("home.musicSettings"), systemImage: "slider.horizontal.3")
                            .labelStyle(.iconOnly)
                            .glassCircleButton()
                    }
                    .accessibilityLabel(L.string("home.musicSettings"))
                }
            }
            .sheet(isPresented: $showSettings) {
                // (1.0.96) Pass the own model: without it the
                // servers + local sections never rendered here
                // (`SettingsView` gates them on `ownModel`), so
                // Jack saw no servers/local in this sheet.
                SettingsView(
                    settingsStore: viewModel.settingsStore,
                    subscription: viewModel.subscription,
                    lxSources: viewModel.lxSources,
                    extSources: viewModel.extSources,
                    healthStore: viewModel.healthStore,
                    player: viewModel.player,
                    ownModel: MusicOwnModel.shared
                )
            }
            // (1.0.53) No `.navigationDestination(isPresented:)`
            // for the history-all and my-playlists rows any more:
            // they are plain NavigationLinks now (see
            // `historySeeAllRow` and `playlistsShelf`). Yingxia
            // pushes these through its path-based `RouteLink`
            // (`App/RootView.swift:781`, `App/MusicView.swift:489`),
            // and this stack's own liked/downloads rows — plain
            // NavigationLinks — always worked; the `isPresented:`
            // destinations on the same stack are the odd ones out,
            // and mixing the two mechanisms is the known failure
            // mode (a push can land underneath the current page).
            // The album/artist destinations stay `isPresented:`:
            // they are set programmatically from pushed pages, and
            // Jack has not reported them landing wrong.
            // The album/artist destinations live on the root
            // stack: any pushed page (track list, collection
            // page) can set them through the shared view model
            // and the stack pushes the page.
            .navigationDestination(isPresented: Binding(
                get: { viewModel.albumDestination != nil },
                set: { if !$0 { viewModel.albumDestination = nil } }
            )) {
                if let collection = viewModel.albumDestination {
                    MusicCollectionView(collection: collection, viewModel: viewModel)
                }
            }
            .navigationDestination(isPresented: Binding(
                get: { viewModel.artistDestination != nil },
                set: { if !$0 { viewModel.artistDestination = nil } }
            )) {
                if let name = viewModel.artistDestination {
                    MusicArtistView(name: name, viewModel: viewModel)
                }
            }
        }
    }

    /// The bottom padding after one home section (Yingxia
    /// `MusicHome`, App/MusicView.swift:373-383): 20 after the
    /// continue card, the liked links, my playlists and
    /// downloads; 28 after the browse shelves; none after
    /// recent plays or the empty state — and none after the own
    /// section either (1.0.98 G15): each own row already carries
    /// its own 20pt bottom padding (Yingxia `MusicOwnLinks`,
    /// App/MusicOwnViews.swift:148-176), and `MusicHome` adds
    /// nothing after it, so the gap after the last own row is
    /// 20pt total, not 20 + 20.
    private func sectionBottomPadding(_ section: HomeSection) -> CGFloat {
        switch section {
        case .browse: return 28
        case .history, .empty: return 0
        case .own: return 0
        default: return 20
        }
    }

    // MARK: Toolbar

    /// Player style picker (standard / glass / studio / turntable).
    /// Only the style choice lives here — the Pro trial counting
    /// happens in the player when Now Playing opens, never here.
    private var styleMenu: some View {
        Menu {
            ForEach(PlayerStyle.allCases, id: \.self) { style in
                Button {
                    viewModel.player.setPlayerStyle(style)
                } label: {
                    Label(
                        styleLabel(style),
                        systemImage: viewModel.settingsStore.settings.playerStyle == style ? "checkmark" : "paintpalette"
                    )
                }
            }
        } label: {
            Label(L.string("settings.playerStyle"), systemImage: "paintpalette")
                .labelStyle(.iconOnly)
                .glassCircleButton()
        }
    }

    private func styleLabel(_ style: PlayerStyle) -> String {
        switch style {
        case .standard: return L.string("settings.playerStyle.standard")
        case .glass: return L.string("settings.playerStyle.glass")
        case .studio: return L.string("settings.playerStyle.studio")
        case .turntable: return L.string("settings.playerStyle.turntable")
        }
    }

    // MARK: Top rows

    /// Recent searches (Yingxia `RecentSearches`,
    /// App/GlassKit.swift:1199-1227): a bold title row with a
    /// Clear button above the chips; the chips are the newest
    /// eight (`history.prefix(8)`), in a `ChipRow` — room for
    /// the glass chips' edges inside the strip (6pt) given back
    /// outside, so the first chip still lines up with the page.
    private var recentSearchChips: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(L.string("search.recentTitle")).font(.headline)
                Spacer()
                Button(L.string("home.clear")) {
                    viewModel.recentSearches.clear()
                }
                .buttonStyle(.plain).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            }
            ScrollStrip {
                GlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(viewModel.recentSearches.queries.prefix(8), id: \.self) { query in
                            Button {
                                // Yingxia's recent-search tap
                                // (`MusicView.swift:46-56`): the
                                // query goes in the field, it is
                                // remembered, and it searches at
                                // once — here the field fills, the
                                // search view mounts, and its
                                // debounced run follows (350 ms).
                                searchQuery = query
                                viewModel.recentSearches.add(query)
                            } label: {
                                Text(query)
                            }
                            .buttonStyle(GlassChipStyle(selected: false))
                            .contextMenu {
                                // Yingxia `RecentSearches.chip`
                                // (`App/GlassKit.swift:1228-1237`, HEAD
                                // 1e1ac37): a long press offers to
                                // forget just that one — Delete,
                                // destructive, trash icon.
                                Button(role: .destructive) {
                                    viewModel.recentSearches.remove(query)
                                } label: {
                                    Label(L.string("home.delete"), systemImage: "trash")
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 6)
            }
            .padding(.horizontal, -6)
        }
        .padding(.bottom, 8)
    }

    // MARK: Sections

    /// The home as one block (1.0.135, Yingxia `MusicHome`,
    /// `App/MusicView.swift:427-524`, HEAD 65973f8): every
    /// section a conditional view inside a single VStack, in
    /// `MusicHomeSections` order — resume → likedSongs →
    /// likedCollections → likedArtists → downloads →
    /// playlists → own → browse → history (→ empty). Gating
    /// stays the model's (`homeSections`); this only renders
    /// what it returns, each section with its own bottom
    /// padding (20, shelves 28) and the stack's 2pt spacing,
    /// exactly the layout the per-section lazy children had.
    /// History rows are a conditional ForEach inside the
    /// block, as Yingxia's (`:495-516`: header, rows, See
    /// All) — no longer direct LazyVStack children (1.0.66).
    /// That split cured the tap blank when the history
    /// VStack was one ~1300pt lazy item that could unload
    /// whole; the whole-home block cannot unload while any
    /// of the page shows, so the mechanism does not return
    /// (device check still required — see the version
    /// report). "My Playlists" keeps its eager shelf inside
    /// the block, unchanged (Jack's own shelf).
    private var homeContent: some View {
        let sections = homeSections
        return VStack(alignment: .leading, spacing: 2) {
            if sections.contains(.resume) {
                sectionView(.resume)
                    .padding(.bottom, sectionBottomPadding(.resume))
            }
            if sections.contains(.likedSongs) {
                sectionView(.likedSongs)
                    .padding(.bottom, sectionBottomPadding(.likedSongs))
            }
            if sections.contains(.likedCollections) {
                sectionView(.likedCollections)
                    .padding(.bottom, sectionBottomPadding(.likedCollections))
            }
            if sections.contains(.likedArtists) {
                sectionView(.likedArtists)
                    .padding(.bottom, sectionBottomPadding(.likedArtists))
            }
            if sections.contains(.downloads) {
                sectionView(.downloads)
                    .padding(.bottom, sectionBottomPadding(.downloads))
            }
            if sections.contains(.playlists) {
                sectionView(.playlists)
                    .padding(.bottom, sectionBottomPadding(.playlists))
            }
            if sections.contains(.own) {
                sectionView(.own)
                    .padding(.bottom, sectionBottomPadding(.own))
            }
            if sections.contains(.browse) {
                sectionView(.browse)
                    .padding(.bottom, sectionBottomPadding(.browse))
            }
            if sections.contains(.history), !viewModel.recentHistory.isEmpty {
                recentSectionHeader
                ForEach(viewModel.recentHistory, id: \.id) { entry in
                    historyEntryRow(entry)
                }
                if viewModel.historyTotalCount > 20 {
                    historySeeAllRow
                }
            }
            if sections.contains(.empty) {
                sectionView(.empty)
                    .padding(.bottom, sectionBottomPadding(.empty))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func sectionView(_ section: HomeSection) -> some View {
        switch section {
        case .resume:
            if let point = viewModel.resumablePoint {
                continueCard(point)
            }
        case .likedSongs:
            if !viewModel.favorites.tracks.isEmpty {
                NavigationLink {
                    LikedSongsView(viewModel: viewModel)
                } label: {
                    homeLinkRow(
                        glyph: SectionGlyph(icon: "heart.fill", tint: Self.favoritesRose),
                        title: L.string("home.likedSongs"),
                        subtitle: String(format: L.string("home.likedSongsCount"), viewModel.favorites.tracks.count)
                    )
                }
                .buttonStyle(.plain)
            }
        case .likedCollections:
            if !viewModel.favorites.collections.isEmpty {
                NavigationLink {
                    LikedCollectionsView(viewModel: viewModel)
                } label: {
                    homeLinkRow(
                        glyph: likedCollectionsGlyph,
                        title: L.string("home.likedCollections"),
                        subtitle: String(format: L.string("home.likedCollectionsCount"), viewModel.favorites.collections.count)
                    )
                }
                .buttonStyle(.plain)
            }
        case .likedArtists:
            // (1.0.107) Liked Artists (Yingxia #5389:
            // `MusicLikedArtistsLink`, `App/MusicLikedArtistsView.swift:31-51`,
            // gated on a non-empty list at `App/MusicView.swift:462-463`):
            // after liked collections, before playlists. The count
            // is Yingxia `MusicCount.artists`
            // (`Sources/TVCore/Localization.swift:65-67`), singular
            // included.
            if !viewModel.favorites.artists.isEmpty {
                NavigationLink {
                    MusicLikedArtistsView(viewModel: viewModel)
                } label: {
                    homeLinkRow(
                        glyph: likedArtistsGlyph,
                        title: L.string("home.likedArtists"),
                        subtitle: viewModel.favorites.artists.count == 1
                            ? L.string("home.likedArtistCountOne")
                            : String(format: L.string("home.likedArtistsCount"), viewModel.favorites.artists.count)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("music.likedArtists")
            }
        case .playlists:
            if !viewModel.playlists.isEmpty {
                playlistsShelf
            }
        case .downloads:
            // (1.0.83) Always shown, even with zero cached songs —
            // the link is the only way into the cached-songs page,
            // and gating it on `hasDownloads` made the empty page
            // unreachable. Yingxia's own Music page does gate it
            // (`App/MusicView.swift:356, 381`), but its
            // always-visible route is the app-level Downloads tab
            // (`App/MoreView.swift:35, 37`), which this plugin does
            // not have; the link component itself has no internal
            // gating (`App/MusicDownloadsView.swift:442-483`), and
            // the empty subtitle reads "0 songs" per `details`
            // (`:474-475`).
            NavigationLink {
                MusicDownloadsView(downloadsStore: viewModel.downloadsStore, player: viewModel.player, viewModel: viewModel)
            } label: {
                homeLinkRow(
                    glyph: SectionGlyph(icon: "arrow.down.circle.fill", tint: viewModel.settingsStore.settings.themeTeal),
                    title: L.string("home.downloads"),
                    subtitle: downloadsSubtitle
                )
            }
            .buttonStyle(.plain)
        case .own:
            // (1.0.93) The listener's own servers and folders
            // (Yingxia `MusicOwnLinks`, `MusicView.swift:451`,
            // 65b207d): one row per server plus the local row,
            // nothing until set up in Settings — the gating lives
            // in `MusicHomeSections.sections`, this only renders.
            // The "我的歌单" shelf above is untouched.
            MusicOwnLinks(viewModel: viewModel)
        case .browse:
            MusicBrowseShelves(
                sections: viewModel.browseModel.sections,
                loading: viewModel.browseModel.loading,
                incomplete: viewModel.browseModel.incomplete,
                likedCollectionIDs: Set(viewModel.favorites.collections.map(\.id)),
                viewModel: viewModel,
                onRetry: { Task { await viewModel.browseModel.load(bypassBackoff: true) } },
                onToggleLike: { collection in Task { await viewModel.toggleLike(collection: collection) } })
            .equatable()
        case .history:
            // `.history` never reaches here: its title row, rows
            // and See All render in `homeContent` (1.0.135),
            // conditional views inside the one home block.
            // This case exists only so the switch stays
            // exhaustive (1.0.67).
            EmptyView()
        case .empty:
            emptyState
        }
    }

    /// "我的歌单" as a horizontal shelf (1.0.12): Jack asked for
    /// the saved playlists to be laid out like the other home
    /// categories (the browse shelves), not hidden behind a single
    /// link row. Same shelf metrics as the browse shelves (148pt
    /// covers, 14pt spacing, title row with chevron opening the
    /// full list page). Tap a card opens that playlist;
    /// long-press refreshes or deletes it, as on the list page.
    private var playlistsShelf: some View {
        VStack(alignment: .leading, spacing: 8) {
            // (1.0.53) A plain NavigationLink, like the liked and
            // downloads rows and like Yingxia's `RouteLink` for
            // this shelf (`App/MusicView.swift:489`) — the old
            // Button + `.navigationDestination(isPresented:)` is
            // the same mixed-mechanism pattern that sent the
            // history See All to the wrong page (Bug 1).
            NavigationLink {
                MyPlaylistsView(viewModel: viewModel)
            } label: {
                HStack(spacing: 4) {
                    Text(L.string("home.myPlaylists"))
                        .font(.title3.bold())
                    Image(systemName: "chevron.right")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            ScrollStrip {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(viewModel.playlists) { playlist in
                        NavigationLink {
                            TrackListView(playlist: playlist, viewModel: viewModel)
                        } label: {
                            PlaylistShelfCard(playlist: playlist, directory: viewModel.context.storage.dataDirectory, revision: viewModel.artworkRevision)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button {
                                // (1.0.99, G5) The new name is asked
                                // for at the root (`MusicPlaylistPrompt`),
                                // not by an alert on this page.
                                viewModel.playlistPrompt = MusicPlaylistPrompt(.rename(playlist.playlistId))
                            } label: {
                                Label(L.string("home.rename"), systemImage: "pencil")
                            }
                            Button {
                                Task { await viewModel.refresh(playlist) }
                            } label: {
                                Label(L.string("home.refresh"), systemImage: "arrow.clockwise")
                            }
                            Button(role: .destructive) {
                                viewModel.delete(playlist)
                            } label: {
                                Label(L.string("home.delete"), systemImage: "trash")
                            }
                        }
                    }
                }
                .padding(.horizontal, 2)
                .padding(.vertical, 2)
            }
        }
    }

    /// Yingxia `Brand.rose` (App/GlassKit.swift:613): the
    /// favorites glyph tint, fixed across themes.
    private static let favoritesRose = Color(red: 0.95, green: 0.38, blue: 0.42)

    /// The downloads subtitle (Yingxia `MusicDownloadsLink.
    /// details`, `App/MusicDownloadsView.swift:474-483`): "%lld
    /// songs", plus the in-progress non-failed count ("%lld
    /// caching") while downloads are running, plus the total
    /// size when there is one, joined with " · ". The caching
    /// count reads the player's queue — the store holds
    /// finished files only, so the queue is where the songs
    /// on their way live.
    private var downloadsSubtitle: String {
        var parts = [String(format: L.string("home.tracksCount"), downloadsStore.tracks.count)]
        let running = viewModel.player.downloadQueue?.pending.filter { $0.status != .failed }.count ?? 0
        if running > 0 { parts.append(String(format: L.string("downloads.cachingCount"), running)) }
        let totalSize = downloadsStore.tracks.reduce(Int64(0)) { $0 + $1.size }
        if totalSize > 0 { parts.append(Self.sizeFormatter.string(fromByteCount: totalSize)) }
        return parts.joined(separator: " · ")
    }

    /// Byte count in file style (Yingxia
    /// `DownloadFormat.size`): same formatter as the
    /// downloads page.
    private static let sizeFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    /// The liked-collections tile (Yingxia
    /// `MusicLikedCollectionsLink`, App/MusicView.swift:705):
    /// `square.stack.fill`, white, size art*0.42, semibold,
    /// on a `Brand.rose.gradient` squircle, corner radius
    /// art*0.3 — the collections link does NOT use
    /// `SectionGlyph` (only the songs link does).
    private var likedCollectionsGlyph: some View {
        Image(systemName: "square.stack.fill")
            .font(.system(size: 48 * 0.42, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 48, height: 48)
            .background(Self.favoritesRose.gradient, in: RoundedRectangle(cornerRadius: 48 * 0.3, style: .continuous))
            .accessibilityHidden(true)
    }

    /// The liked-artists tile (Yingxia `MusicLikedArtistsLink`,
    /// App/MusicLikedArtistsView.swift:36-42): `music.mic`, white,
    /// size art*0.42, semibold, on a `Brand.rose.gradient`
    /// squircle, corner radius art*0.3 — like the collections
    /// link, it does NOT use `SectionGlyph`.
    private var likedArtistsGlyph: some View {
        Image(systemName: "music.mic")
            .font(.system(size: 48 * 0.42, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 48, height: 48)
            .background(Self.favoritesRose.gradient, in: RoundedRectangle(cornerRadius: 48 * 0.3, style: .continuous))
            .accessibilityHidden(true)
    }

    /// A home link row (Yingxia `MusicLikedLink` /
    /// `MusicLikedCollectionsLink` / `MusicDownloadsLink`,
    /// App/MusicView.swift:972, :705 and
    /// App/MusicDownloadsView.swift:442): the glyph, title
    /// `.headline`, subtitle `.subheadline` +
    /// `.monospacedDigit()`, chevron `.subheadline`
    /// semibold + `.tertiary`, vertical padding 6. The
    /// 1.0.12–1.0.39 version was self-drawn (44pt tile,
    /// corner radius 10, invented pink→red / blue→teal
    /// gradients, `.subheadline` title, `.footnote`
    /// subtitle, `.secondary` chevron) — Jack 2026-12-08
    /// 15:48/15:54 HST. The NavigationLink around the row
    /// already carries `.buttonStyle(.plain)`, which IS
    /// Yingxia's `glassRow()` on iOS (see GlassKit).
    private func homeLinkRow<Glyph: View>(glyph: Glyph, title: String, subtitle: String) -> some View {
        HStack(spacing: 14) {
            glyph
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    /// The continue-playing card (spec §1): 67pt cover, three
    /// lines (theme-accent "Continue playing" / title .headline /
    /// "artist · source · stopped at mm:ss" .subheadline grey),
    /// theme-accent play.circle.fill on the right. Tap resumes
    /// the WHOLE saved queue (1.0.41, Yingxia
    /// `MusicContinueCard` + `MusicPlaybackSession.resume`):
    /// the stopped track at its saved position, then the rest
    /// of the queue. The middle subtitle segment is the queue's
    /// name (Yingxia `point.queue.source`) when the queue came
    /// from a named list, else the track's platform as before.
    @ViewBuilder
    private func continueCard(_ point: PlaybackResumePoint) -> some View {
        if let track = point.currentTrack {
            Button {
                viewModel.player.resumeFromPoint(point)
            } label: {
                HStack(spacing: 14) {
                    if let cover = track.coverURL {
                        CachedCoverImage(url: cover) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Color.secondary.opacity(0.2)
                        }
                        // Yingxia `MusicArtwork` (App/MusicMiniPlayer.swift:6-40):
                        // a cover's corner radius is `max(4, size * 0.12)` —
                        // 8.06 here, not 10.
                        .frame(width: 48 * 1.4, height: 48 * 1.4)
                        .clipShape(RoundedRectangle(cornerRadius: 48 * 1.4 * 0.12, style: .continuous))
                    } else {
                        Image(systemName: "music.note")
                            .frame(width: 48 * 1.4, height: 48 * 1.4)
                            .background(Color.secondary.opacity(0.2))
                            .clipShape(RoundedRectangle(cornerRadius: 48 * 1.4 * 0.12, style: .continuous))
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        // Yingxia `MusicContinueCard`: the caption and
                        // the play mark both take the theme accent
                        // (`Brand.accent`) — never a fixed purple, so
                        // the button follows the theme (Jack 2026-12-08:
                        // the play button was purple under every theme).
                        Text(L.string("home.resume"))
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(viewModel.settingsStore.settings.themeAccent)
                        Text(track.title)
                            .font(.headline)
                            .lineLimit(1)
                        Text("\(track.displayArtist ?? L.string("player.unknownArtist")) · \(point.source ?? sourceName(for: track)) · \(String(format: L.string("home.stoppedAt"), formatTrackDuration(point.position)))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 48 * 0.6))
                        .foregroundStyle(viewModel.settingsStore.settings.themeAccent)
                }
                .padding(14)
                .contentPanel(cornerRadius: 20)
            }
            .buttonStyle(.plain)
        }
    }

    /// "最近播放" title row with a Clear button. (1.0.66)
    /// Yingxia's home history: title row, each history row
    /// and the See All row, the title's `.padding(.bottom,
    /// 8)` travelling with it. (1.0.135) They now sit inside
    /// the one home block (`homeContent`), as Yingxia's sit
    /// inside `MusicHome` (`App/MusicView.swift:495-516`,
    /// HEAD 65973f8) — the 1.0.66 direct-children split is
    /// superseded by the whole-home single child, which
    /// cannot unload while the page shows. No scroll anchor
    /// (1.0.61/1.0.62 died in a timing race), no inset
    /// change, no tail filler.
    private var recentSectionHeader: some View {
        HStack {
            Text(L.string("history.title"))
                .font(.title2.bold())
            Spacer()
            Button(L.string("home.clear")) {
                Task { await viewModel.clearHistory() }
            }
            .buttonStyle(GlassButtonStyle())
        }
        .padding(.bottom, 8)
    }

    /// One history entry as a row: a collection row when the
    /// entry has a collection, a track row when it has a
    /// track. Rendered inside `homeContent` (1.0.135) — see
    /// `recentSectionHeader`.
    @ViewBuilder
    private func historyEntryRow(_ entry: PlaybackHistoryEntry) -> some View {
        // Yingxia `MusicHome` (`MusicView.swift:480-487`):
        // a history row is a collection row when the entry
        // has a collection, a track row when it has a
        // track. (1.0.53) Entries are keyed by `\.id`
        // (collection id, else track key): keying by the
        // track would collide on nil for collection entries.
        if let collection = entry.collection {
            NavigationLink {
                MusicCollectionView(collection: collection, viewModel: viewModel)
            } label: {
                HistoryCollectionRow(collection: collection)
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button {
                    Task { await viewModel.toggleLike(collection: collection) }
                } label: {
                    Label(
                        L.string(viewModel.isLikedSync(collection: collection) ? "favorites.unlike" : "favorites.like"),
                        systemImage: viewModel.isLikedSync(collection: collection) ? "heart.slash" : "heart")
                }
                Button(role: .destructive) {
                    Task { await viewModel.deleteHistoryEntry(entry) }
                } label: {
                    Label(L.string("history.removeFromHistory"), systemImage: "minus.circle")
                }
            }
        } else if let savedPlaylistID = entry.savedPlaylistID,
                  let playlist = viewModel.playlists.first(where: { $0.playlistId == savedPlaylistID }) {
            // (1.0.54, Task H) A saved list played from its
            // page: the row opens the saved list's own page
            // (`TrackListView`), never the catalog
            // collection page. A deleted list resolves to
            // nothing and renders no row.
            NavigationLink {
                TrackListView(playlist: playlist, viewModel: viewModel)
            } label: {
                HistorySavedPlaylistRow(playlist: playlist, directory: viewModel.context.storage.dataDirectory, revision: viewModel.artworkRevision)
            }
            .buttonStyle(.plain)
            .contextMenu {
                // No Like item: saved lists have no like
                // storage anywhere in the app (FavoritesStore
                // likes tracks + catalog collections only;
                // the My Playlists rows have no Like either)
                // — see 1.0.54 docs, Task H gap.
                Button {
                    viewModel.player.play(playlist: playlist, at: 0, savedPlaylist: playlist)
                } label: {
                    Label(L.string("collection.play"), systemImage: "play.fill")
                }
                .disabled(playlist.tracks.isEmpty)
                Button(role: .destructive) {
                    Task { await viewModel.deleteHistoryEntry(entry) }
                } label: {
                    Label(L.string("history.removeFromHistory"), systemImage: "minus.circle")
                }
            }
        } else if let track = entry.track {
            // Yingxia `MusicTrackRow` (`App/MusicView.swift:580-584, 587-650`, HEAD 1e1ac37): the
            // home history rows are the shared row — cover, title, subtitle, version-tag `Pill`s,
            // activity mark, download slot, duration — with the tappable 17pt `MusicRowHeart`
            // beside it (`:582`, outline when unliked), NOT inside the row's button: a heart tap
            // likes without playing. The shared row bundles row + heart, so history passes
            // `showsFavoriteMark: false` (Yingxia's own option, `:560-562`) and puts the same
            // `MusicRowHeart` beside the button, exactly as Yingxia structures it. The button
            // form stays (1.0.56: the gesture form was the one deviation from Yingxia on this tap
            // path; Jack 2026-12-09 02:23 HST still saw a blank page on a song tap) — the row IS
            // a Button whose action plays the track (`store.music.play(track)`, `:501`).
            HStack(spacing: 4) {
                Button {
                    viewModel.playHistoryEntry(entry)
                } label: {
                    MusicTrackRow(track: track, viewModel: viewModel,
                                  showsFavoriteMark: false,
                                  downloadedMark: downloadsStore.tracks.contains { $0.id == track.videoId })
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    TrackRowMenu(
                        viewModel: viewModel,
                        track: track,
                        play: { viewModel.playHistoryEntry(entry) },
                        removeFromHistory: {
                            Task { await viewModel.deleteHistoryEntry(entry) }
                        }
                    )
                }
                MusicRowHeart(track: track, viewModel: viewModel)
            }
        }
    }

    /// Yingxia `MusicHome` (App/MusicView.swift:417): the
    /// "See All" row shows when the history holds MORE than
    /// 20 — the total count, not the home list's own
    /// 20-entry cap (at exactly 20 there is nothing more
    /// to see).
    private var historySeeAllRow: some View {
        // (1.0.53, Bug 1) A plain NavigationLink, exactly
        // like Yingxia's See All, which is a `RouteLink`
        // (`App/MusicView.swift:489-500`) — `RouteLink` is
        // a `NavigationLink(value:)` on the stack's path
        // (`App/RootView.swift:781-801`). The old Button +
        // `.navigationDestination(isPresented:)` on this
        // same stack landed on the Now Playing page on
        // device: this stack mixes value-less
        // NavigationLinks (liked, downloads) with
        // `isPresented:` destinations, and mixing the two
        // is the known failure mode — a push can land
        // underneath the current page, and the visible
        // page is whatever was already on top. The
        // sibling NavigationLink rows always landed right.
        NavigationLink {
            HistoryAllView(viewModel: viewModel)
        } label: {
            HStack(spacing: 14) {
                Text(L.string("home.viewAll"))
                    .font(.headline)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// The home empty state: Yingxia `EmptyPage` (App/MusicView.swift:430-434
    /// + App/StateViews.swift:48-105, 144-168) — a `StateMessage` at
    /// page scale on the canvas, at least 420pt tall: the 96pt glass
    /// disc, the 24pt bold title, the 15pt message, the prominent
    /// Music Settings button with its icon. The copy keeps Aloha's
    /// name (Jack's override), not Yingxia's.
    private var emptyState: some View {
        VStack(spacing: 20) {
            StateArtDisc(
                symbol: "music.note",
                size: 96,
                tint: stateToneTint(settings: viewModel.settingsStore.settings)
            )
            .padding(.bottom, 20 * 0.35)
            VStack(spacing: 20 * 0.4) {
                Text(L.string("home.emptyTitle"))
                    .font(.system(size: 24, weight: .bold))
                Text(L.string("home.emptyBody"))
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 420)
            Button {
                showSettings = true
            } label: {
                Label(L.string("home.musicSettings"), systemImage: "slider.horizontal.3")
                    .padding(.horizontal, 8)
            }
            // (1.0.52) Yingxia `EmptyPage`'s action button is
            // `.controlButton(prominent:)` (`StateViews.swift:154-155`),
            // filled with `Brand.accent` (`GlassKit.swift:2181-2182`) —
            // the untinted default filled it with the system accent.
            .buttonStyle(GlassButtonStyle(prominent: true, tint: viewModel.settingsStore.settings.themeAccent))
            .padding(.top, 20 * 0.35)
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 420)
        .padding(16)
    }

    /// The shelf card's source name: YouTube / Spotify by brand
    /// name, sourced lists by their platform's localised name.
    private func sourceName(for track: PlaylistTrack) -> String {
        switch track.effectiveSource {
        case .youtube: return "YouTube"
        case .spotify: return "Spotify"
        case .qq: return L.platformName(.qq)
        case .netease: return L.platformName(.netease)
        case .kuwo: return L.platformName(.kuwo)
        case .migu: return L.platformName(.migu)
        case .ext: return L.platformName(.ext)
        }
    }
}

/// Shows `content` only while the search field is in use — Yingxia `WhileSearching`
/// (`App/MusicView.swift:10-25`, HEAD 1e1ac37): the state is read here, in a view inside the
/// page, because a view that applies `.searchable` itself never sees `isSearching` turn on.
/// The home's `.searchable` sits on the page's `Group`; this wrapper sits inside the page, so
/// it sees the field's focus. (1.0.98 G1: the chips used to show whenever the query was empty,
/// even with the field untouched.)
private struct WhileSearching<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.isSearching) private var isSearching

    var body: some View {
        if isSearching { content }
    }
}

/// A saved-playlist card for the home shelf (1.0.12): first
/// track's cover (Yingxia's rule for playlist covers), title,
/// "N 首歌曲". Same 148pt metrics as the browse shelf cards.
private struct PlaylistShelfCard: View {
    let playlist: SavedPlaylist
    let directory: URL
    var revision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            // (1.0.99) Yingxia `PlaylistArtwork` (G1): the photo the list was given,
            // else the first song's cover, as before. The shadow stays on the artwork
            // itself, so a custom photo lifts off the canvas like a cover does.
            PlaylistArtwork(playlistId: playlist.playlistId, directory: directory, size: 148, revision: revision) {
                if let cover = playlist.tracks.first?.coverURL {
                    // (1.0.87) The cover goes through the shared cache
                    // (Yingxia `PosterImage`, `App/GlassKit.swift:2862`),
                    // not a bare `AsyncImage`: a rebuilt row draws the
                    // cached cover at once instead of re-downloading it
                    // while the card shows the grey block.
                    CachedCoverImage(url: cover) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.secondary.opacity(0.2)
                    }
                    .frame(width: 148, height: 148)
                    .clipped()
                    // Yingxia `MusicArtwork` (App/MusicMiniPlayer.swift:6-40):
                    // a cover's corner radius is `max(4, size * 0.12)` —
                    // 17.76 here. (The spec §1 "圆角 12" is the tile's
                    // hover overlay, App/MusicMacBrowse.swift:116, not
                    // the cover's own clip.)
                    .clipShape(RoundedRectangle(cornerRadius: 148 * 0.12, style: .continuous))
                } else {
                    Image(systemName: "music.note.list")
                        .font(.title)
                        .foregroundStyle(.secondary)
                        .frame(width: 148, height: 148)
                        .background(Color.secondary.opacity(0.2))
                        .clipShape(RoundedRectangle(cornerRadius: 148 * 0.12, style: .continuous))
                }
            }
            // The cover lifts off the canvas, as Yingxia's
            // shelf tile does (`MusicCollectionTile`,
            // App/MusicMacBrowse.swift: `.shadow(color:
            // .black.opacity(0.12), radius: 6, y: 3)`).
            .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.displayTitle)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Text(String(format: L.string("home.tracksCount"), playlist.tracks.count))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(width: 148, alignment: .top)
    }
}

// MARK: - My playlists (vertical list page)

/// The "我的歌单" list page: one row per saved playlist. The old
/// vertical list was replaced by a horizontal shelf in 1.0.3; the
/// 1.0.9 home entry point needs a list page again, so this is a
/// plain list (cover thumb, title, count, date) opening the same
/// TrackListView the shelf cards open.
struct MyPlaylistsView: View {
    @ObservedObject var viewModel: AlohaViewModel
    /// The playlist whose track list is open (1.0.47): a Button +
    /// `.navigationDestination`, NOT a NavigationLink — a List draws
    /// its own disclosure chevron beside every NavigationLink row,
    /// which stacked on Yingxia's single hand-drawn chevron
    /// (`MusicPlaylistViews.swift:189`) as a double `>>` on device
    /// (Jack 2026-12-08). Same pattern as `LikedCollectionsView`.
    @State private var selectedPlaylist: SavedPlaylist?

    var body: some View {
        List {
            // Yingxia `MusicPlaylistsView` (App/MusicPlaylistViews.swift:94-120):
            // a "New Playlist" button leads the page, then the
            // empty state or the rows.
            Section {
                // (1.0.97) Yingxia `MusicPlaylistsView`
                // (`App/MusicPlaylistViews.swift:161-175`, c7e2eba
                // and HEAD 1e1ac37 — identical; HEAD 903fe33
                // `:156-175`): a VStack (spacing 14) holds an
                // HStack (spacing 12) with the New Playlist
                // button and the import link side by side, the
                // HStack `.fixedSize()`, the VStack
                // `.padding(.bottom, 20)`. The 1.0.93 port put the
                // two in separate List rows (stacked); Jack's
                // screenshot caught it — they belong in one row.
                // (1.0.110) Jack's 1.0.109 screenshot: both buttons
                // lost their text — an oversized "+" capsule and
                // a bare import icon with the List's chevron.
                // Yingxia's page is a ScrollView + LazyVStack;
                // this page is a List (1.0.39/1.0.47), and inside
                // a List row a raw `Label` misrenders in this
                // plugin (see `ControlButtonLabel`,
                // GlassKit.swift) while a NavigationLink gets
                // disclosure-row treatment. Both labels are
                // spelled out with `ControlButtonLabel`, like
                // every other glass button here, and the import
                // link is a Button + destination (see
                // `MusicImportPlaylistLink`).
                HStack(spacing: 12) {
                    Button {
                        // (1.0.99, G5) The name is asked for at the
                        // root (`MusicPlaylistPrompt`), not by an
                        // alert on this page: Yingxia asks for names
                        // on these pages only, at the root of the
                        // window (`MusicPlaylistViews.swift:78-80`).
                        viewModel.playlistPrompt = MusicPlaylistPrompt(.create([], moveFrom: nil))
                    } label: {
                        ControlButtonLabel(title: L.string("search.newPlaylist"), systemImage: "plus")
                    }
                    .buttonStyle(GlassButtonStyle())
                    MusicImportPlaylistLink(viewModel: viewModel)
                }
                .fixedSize()
                // (1.0.47) The button row's own insets are 0
                // vertical (they must not add to the 20) and 16
                // horizontal, so it lines up with the 16-inset
                // rows below it.
                .padding(.bottom, 20)
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            if viewModel.playlists.isEmpty {
                // Yingxia `EmptyResults` (App/StateViews.swift:48-105,
                // 172-198) at section scale: the 76pt glass disc, the
                // 20pt semibold title, the 15pt message, 40pt of
                // vertical room.
                Section {
                    VStack(spacing: 16) {
                        StateArtDisc(
                            symbol: "music.note.list",
                            size: 76,
                            tint: stateToneTint(settings: viewModel.settingsStore.settings)
                        )
                        .padding(.bottom, 16 * 0.35)
                        VStack(spacing: 16 * 0.4) {
                            Text(L.string("myplaylists.noPlaylists"))
                                .font(.system(size: 20, weight: .semibold))
                            Text(L.string("myplaylists.noPlaylistsMessage"))
                                .font(.system(size: 15))
                                .foregroundStyle(.secondary)
                        }
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                    .padding(.horizontal, 16)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            } else {
                ForEach(viewModel.playlists) { playlist in
                    Button {
                        selectedPlaylist = playlist
                    } label: {
                        // Yingxia `MusicPlaylistsView` row
                        // (App/MusicPlaylistViews.swift:180-191):
                        // the cover, the name, and "%lld songs" —
                        // nothing else in the subtitle — plus the
                        // single hand-drawn chevron at :189
                        // (`.subheadline` semibold tertiary). The
                        // row is a Button, not a NavigationLink, so
                        // the List draws no second chevron (1.0.47).
                        HStack(spacing: 14) {
                            // (1.0.99) Yingxia `PlaylistArtwork` (G1): the photo the list was given,
                            // else the first song's cover, as before.
                            PlaylistArtwork(playlistId: playlist.playlistId, directory: viewModel.context.storage.dataDirectory, size: 48, revision: viewModel.artworkRevision) {
                                if let cover = playlist.tracks.first?.coverURL {
                                    CachedCoverImage(url: cover) { image in
                                        image.resizable().scaledToFill()
                                    } placeholder: {
                                        Color.secondary.opacity(0.2)
                                    }
                                    .frame(width: 48, height: 48)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                } else {
                                    Image(systemName: "music.note")
                                        .frame(width: 48, height: 48)
                                        .background(Color.secondary.opacity(0.2))
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                }
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(playlist.displayTitle)
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(String(format: L.string("home.tracksCount"), playlist.tracks.count))
                                    .font(.subheadline)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            if viewModel.refreshingPlaylistId == playlist.playlistId {
                                ProgressView()
                            }
                            Image(systemName: "chevron.right")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 6)
                        // (1.0.116) Yingxia's row label carries
                        // `.contentShape(Rectangle())`
                        // (`App/MusicPlaylistViews.swift:194`, HEAD
                        // c54e6c7), so the whole row — including the
                        // Spacer gap — opens the playlist. Without
                        // it only the cover, name and chevron
                        // responded (Jack 2026-12-11 01:34 HST:
                        // tapping the blank area did nothing).
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button {
                            viewModel.player.play(playlist: playlist, at: 0, savedPlaylist: playlist)
                        } label: {
                            Label(L.string("collection.play"), systemImage: "play.fill")
                        }
                        .disabled(playlist.tracks.isEmpty)
                        Button {
                            // (1.0.99, G5) The new name is asked for
                            // at the root (`MusicPlaylistPrompt`),
                            // not by an alert on this page.
                            viewModel.playlistPrompt = MusicPlaylistPrompt(.rename(playlist.playlistId))
                        } label: {
                            Label(L.string("home.rename"), systemImage: "pencil")
                        }
                        Button {
                            Task { await viewModel.refresh(playlist) }
                        } label: {
                            Label(L.string("home.refresh"), systemImage: "arrow.clockwise")
                        }
                        Divider()
                        // (1.0.116) Yingxia's row menu says "Delete
                        // Playlist" (`App/MusicPlaylistViews.swift:205`),
                        // not a bare "Delete".
                        Button(role: .destructive) {
                            viewModel.delete(playlist)
                        } label: {
                            Label(L.string("tracklist.deletePlaylist"), systemImage: "trash")
                        }
                    }
                }
                // (1.0.39) Rows sit on the theme canvas: this
                // ForEach clears its rows and hides their
                // separators. Yingxia's equivalent list page is
                // a ScrollView + LazyVStack on the canvas
                // (`MusicRecentlyPlayedView`,
                // MusicView.swift:1188), rows with no separators.
                // (1.0.47) Yingxia's collection-row rhythm
                // (`MusicView.swift:387,801-830`): 2pt between rows,
                // 6pt above and below, so cover to cover is
                // 6 + 2 + 6 = 14pt. A List stacks its rows at 0, so
                // each row takes 1pt of inset top and bottom
                // (6 + 1 + 1 + 6 = 14pt). Leading/trailing 16 is
                // `Layout.gutter`.
                .listRowInsets(EdgeInsets(top: 1, leading: 16, bottom: 1, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
        // The theme canvas (1.0.35, Yingxia `screenBackdrop`):
        // a plain List, so its rows stay transparent and the
        // canvas shows — the default grouped List drew opaque
        // section cards over it, and this page showed no theme
        // on device (Jack 2026-12-08 15:17 HST). The frame is
        // Yingxia's `screenBackdrop` itself, which sizes the
        // canvas to the whole page. (1.0.39) The 1.0.37 round
        // put `.listRowBackground(Color.clear)` on the List
        // itself; that never reaches the rows — the modifier
        // belongs on the row, here the ForEach — so on device
        // the playlist rows still rendered as one white box
        // with hairline separators (Jack 2026-12-08 15:39 HST).
        .listStyle(.plain)
        // (1.0.47) Yingxia's sections sit 2pt apart
        // (`MusicLayout.rowSpacing`, `MusicView.swift:387`).
        // With the button's 20pt bottom padding, the 2pt section
        // spacing and the first row's 1pt top inset, button to
        // first row is 20 + 2 + 1 + 6 = 29pt
        // (Yingxia: 20 + 2 + 6 = 28pt).
        .listSectionSpacing(2)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ThemeBackdrop(settings: viewModel.settingsStore.settings) }
        .navigationTitle(L.string("home.myPlaylists"))
        .navigationBarTitleDisplayMode(.inline)
        // (1.0.54) Yingxia `musicPlayerInset`: this page carries its own strip inset.
        .alohaPlayerInset(player: viewModel.player, contentGap: 16)
        .navigationDestination(isPresented: Binding(
            get: { selectedPlaylist != nil },
            set: { if !$0 { selectedPlaylist = nil } }
        )) {
            if let playlist = selectedPlaylist {
                TrackListView(playlist: playlist, viewModel: viewModel)
            }
        }
    }
}

// MARK: - All recent plays

/// The full recent list (up to the store's 50), with per-entry
/// delete. Reached from the home "View all" row.
/// A history collection row, shared by the home history list and
/// the Recently Played page (Yingxia `MusicCollectionRow`,
/// `App/MusicView.swift:820-847`): a `RouteLink` to the collection
/// page, HStack gap 14, 48pt art (album `square.stack`, playlist
/// `music.note.list` when no cover), VStack spacing 3, title
/// `.headline` 1 line primary, details `.subheadline` secondary 1
/// line, chevron `.subheadline` semibold tertiary, row
/// `.padding(.vertical, 6)`. Details are Yingxia
/// `MusicCollectionRow.details()` (`MusicView.swift:863`):
/// subtitle · count · year · platform, joined \" · \".
private struct HistoryCollectionRow: View {
    let collection: MusicCollection

    var body: some View {
        HStack(spacing: 14) {
            if let url = collection.artworkURL {
                CachedCoverImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.secondary.opacity(0.2)
                }
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                Image(systemName: collection.kind == .album ? "square.stack" : "music.note.list")
                    .frame(width: 48, height: 48)
                    .background(Color.secondary.opacity(0.2))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(collection.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(Self.detailsText(collection))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 6)
        // Yingxia `MusicCollectionRow` (`MusicView.swift:838-868`): the link label carries
        // `.contentShape(Rectangle())`, so the whole row — including the Spacer gap — is the
        // link's hit area. Without it only the text and the chevron respond (Jack 2026-12-09
        // 02:23 HST: the blank middle of a collection row did not open it).
        .contentShape(Rectangle())
    }

    static func detailsText(_ collection: MusicCollection) -> String {
        var parts: [String] = []
        if let subtitle = collection.subtitle, !subtitle.isEmpty {
            parts.append(subtitle)
        }
        if let count = collection.trackCount {
            parts.append(String(format: L.string("home.tracksCount"), count))
        }
        if let year = collection.year {
            parts.append(year)
        }
        parts.append(L.platformName(collection.platform))
        return parts.joined(separator: " · ")
    }
}

/// A saved-list row in Recently Played (1.0.54, Task H): the same
/// visible shape as Yingxia's `MusicCollectionRow` — 48pt art, title
/// `.headline`, details `.subheadline` secondary, chevron — because
/// that is what a playlist row looks like in Yingxia's history
/// (`MusicView.swift:480-487`). The list itself has no Yingxia
/// counterpart (Yingxia's history only knows catalog collections);
/// the row resolves the live saved list, so renames and syncs show
/// fresh. Tapping opens the saved list's own page (`TrackListView`),
/// never the catalog collection page.
private struct HistorySavedPlaylistRow: View {
    let playlist: SavedPlaylist
    let directory: URL
    var revision = 0

    var body: some View {
        HStack(spacing: 14) {
            // (1.0.99) Yingxia `PlaylistArtwork` (G1): the photo the list was given,
            // else the first song's cover, as before.
            PlaylistArtwork(playlistId: playlist.playlistId, directory: directory, size: 48, revision: revision) {
                if let cover = playlist.tracks.first?.coverURL {
                    CachedCoverImage(url: cover) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.secondary.opacity(0.2)
                    }
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                } else {
                    Image(systemName: "music.note.list")
                        .frame(width: 48, height: 48)
                        .background(Color.secondary.opacity(0.2))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(playlist.displayTitle)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(Self.detailsText(playlist))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 6)
        // Same as `HistoryCollectionRow` above (Yingxia `MusicCollectionRow`,
        // `MusicView.swift:838-868`): the label carries `.contentShape(Rectangle())`, so the
        // whole row — including the Spacer gap — is the link's hit area.
        .contentShape(Rectangle())
    }

    static func detailsText(_ playlist: SavedPlaylist) -> String {
        let source: String
        switch playlist.effectiveSource {
        case .youtube: source = "YouTube"
        case .spotify: source = "Spotify"
        case .qq: source = L.platformName(.qq)
        case .netease: source = L.platformName(.netease)
        case .kuwo: source = L.platformName(.kuwo)
        case .migu: source = L.platformName(.migu)
        case .ext: source = L.platformName(.ext)
        }
        return [String(format: L.string("home.tracksCount"), playlist.tracks.count), source]
            .joined(separator: " · ")
    }
}

struct HistoryAllView: View {
    @ObservedObject var viewModel: AlohaViewModel
    /// The downloads store is observed directly so a downloaded
    /// track's mark appears as soon as the download lands.
    @ObservedObject private var downloadsStore: DownloadsStore
    @State private var entries: [PlaybackHistoryEntry] = []

    init(viewModel: AlohaViewModel) {
        self.viewModel = viewModel
        _downloadsStore = ObservedObject(wrappedValue: viewModel.downloadsStore)
    }

    var body: some View {
        // (1.0.57) Yingxia `MusicRecentlyPlayedView`
        // (`App/MusicView.swift:1214-1244`, HEAD 3744f16): the page
        // is a ScrollView + LazyVStack on the canvas, not a List —
        // the List's scroll handling on safe-area change is the one
        // container-level difference from Yingxia on this page
        // (Jack 2026-12-09 03:01 HST: tapping a song here pushed
        // the content off-screen; a swipe brought it back). Same
        // rows, same header, same strip inset.
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                // Yingxia `MusicRecentlyPlayedView`
                // (`App/MusicView.swift:1218-1223`): the page repeats
                // the home header — "Recently Played" with a Clear
                // button — above the same rows.
                HStack {
                    Text(L.string("history.title"))
                        .font(.title2.bold())
                    Spacer()
                    Button(L.string("home.clear")) {
                        Task {
                            await viewModel.clearHistory()
                            entries = await viewModel.loadAllHistory()
                        }
                    }
                    .buttonStyle(GlassButtonStyle())
                }
                .padding(.bottom, 8)
            ForEach(entries, id: \.id) { entry in
                // Yingxia `MusicRecentlyPlayedView`
                // (`MusicView.swift:1488+`): a row is a collection
                // row when the entry has a collection, a track row
                // when it has a track — the same branch as the home
                // history list (`MusicView.swift:480-487`). (1.0.53)
                // Entries are keyed by `\.id`, not `\.track`:
                // collection entries have no track.
                if let collection = entry.collection {
                    NavigationLink {
                        MusicCollectionView(collection: collection, viewModel: viewModel)
                    } label: {
                        HistoryCollectionRow(collection: collection)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button {
                            Task { await viewModel.toggleLike(collection: collection) }
                        } label: {
                            Label(
                                L.string(viewModel.isLikedSync(collection: collection) ? "favorites.unlike" : "favorites.like"),
                                systemImage: viewModel.isLikedSync(collection: collection) ? "heart.slash" : "heart")
                        }
                        Button(role: .destructive) {
                            Task {
                                await viewModel.deleteHistoryEntry(entry)
                                entries = await viewModel.loadAllHistory()
                            }
                        } label: {
                            Label(L.string("history.removeFromHistory"), systemImage: "minus.circle")
                        }
                    }
                } else if let savedPlaylistID = entry.savedPlaylistID,
                          let playlist = viewModel.playlists.first(where: { $0.playlistId == savedPlaylistID }) {
                    // (1.0.54, Task H) Same as the home list: opens
                    // the saved list's own page.
                    NavigationLink {
                        TrackListView(playlist: playlist, viewModel: viewModel)
                    } label: {
                        HistorySavedPlaylistRow(playlist: playlist, directory: viewModel.context.storage.dataDirectory, revision: viewModel.artworkRevision)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button {
                            viewModel.player.play(playlist: playlist, at: 0, savedPlaylist: playlist)
                        } label: {
                            Label(L.string("collection.play"), systemImage: "play.fill")
                        }
                        .disabled(playlist.tracks.isEmpty)
                        Button(role: .destructive) {
                            Task {
                                await viewModel.deleteHistoryEntry(entry)
                                entries = await viewModel.loadAllHistory()
                            }
                        } label: {
                            Label(L.string("history.removeFromHistory"), systemImage: "minus.circle")
                        }
                    }
                } else if let track = entry.track {
                // (1.0.98 G13, same as the home history rows above)
                // Yingxia `MusicTrackRow` (`App/MusicView.swift:580-584,
                // 587-650`, HEAD 1e1ac37): the See All rows are the
                // shared row — cover, title, subtitle, version-tag
                // `Pill`s, activity mark, download slot, duration —
                // with the tappable 17pt `MusicRowHeart` beside it
                // (`:582`, outline when unliked), NOT inside the
                // row's button: a heart tap likes without playing.
                // The button form stays (1.0.56) — the row IS a
                // Button whose action plays the track.
                HStack(spacing: 4) {
                    Button {
                        viewModel.playHistoryEntry(entry)
                    } label: {
                        MusicTrackRow(track: track, viewModel: viewModel,
                                      showsFavoriteMark: false,
                                      downloadedMark: downloadsStore.tracks.contains { $0.id == track.videoId })
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        TrackRowMenu(
                            viewModel: viewModel,
                            track: track,
                            play: { viewModel.playHistoryEntry(entry) },
                            removeFromHistory: {
                                Task {
                                    await viewModel.deleteHistoryEntry(entry)
                                    entries = await viewModel.loadAllHistory()
                                }
                            }
                        )
                    }
                    MusicRowHeart(track: track, viewModel: viewModel)
                }
                }
            }
            // (1.0.47) Yingxia's row rhythm
            // (`MusicView.swift:387,521`): 2pt between rows, 6pt
            // above and below an unnumbered row, so cover to cover
            // is 6 + 2 + 6 = 14pt — the LazyVStack spacing (2, Yingxia
            // `MusicLayout.rowSpacing`, `MusicView.swift:422`) plus
            // each row's own `.padding(.vertical, 6)`.
            }
            // Yingxia `pageContainer` (`App/GlassKit.swift:735-740`):
            // 16pt gutter on all sides, content at most 1240pt.
            .padding(16)
            .frame(maxWidth: 1240)
            .frame(maxWidth: .infinity)
        }
        // The theme canvas (1.0.35, Yingxia `screenBackdrop`):
        // painted on the ScrollView itself, inside the navigation
        // stack, so it shows. (A plain List needed
        // `.scrollContentBackground(.hidden)` plus a clear
        // background on every row for the same; the ScrollView
        // needs neither — the canvas is just the background.)
        .background { ThemeBackdrop(settings: viewModel.settingsStore.settings) }
        // Yingxia `MusicRecentlyPlayedView` (App/MusicView.swift:1214):
        // the page is titled "Recently Played", the same as the home
        // section — not "全部最近播放".
        .navigationTitle(L.string("history.title"))
        .navigationBarTitleDisplayMode(.inline)
        // (1.0.54) Yingxia `musicPlayerInset`: this page carries its own strip inset.
        // (1.0.57) ScrollView page, so contentGap 0 — the `.padding(16)` above is the
        // gap (1.0.54 rule: List pages pass 16, ScrollView pages 0). Header to first
        // row is now 8 + 2 + 6 = 16pt, exactly Yingxia's (the List's 1pt row insets
        // had made it 17pt).
        .alohaPlayerInset(player: viewModel.player)
        .task {
            entries = await viewModel.loadAllHistory()
        }
    }
}

// MARK: - Duration formatting (shared by the home rows)

/// Yingxia `MusicTime.text` (App/MusicPlayerViews.swift:57-62):
/// "m:ss", the minutes running past 59 — no hour part —
/// and "--:--" when the value is not finite.
func formatTrackDuration(_ seconds: Double) -> String {
    guard seconds.isFinite else { return "--:--" }
    let total = Int(max(0, seconds).rounded(.down))
    return String(format: "%d:%02d", total / 60, total % 60)
}

/// Yingxia `MusicActivityMark` (App/MusicPlayerViews.swift:45-58):
/// busy → spinner, playing → waveform in the theme accent,
/// failed → amber exclamation mark, else the paused speaker;
/// in a fixed 24×24 square, so the row never shifts as the
/// mark changes. The waveform animates (`variableColor`).
private struct RowActivityMark: View {
    let player: PlayerViewModel
    let accent: Color

    var body: some View {
        Group {
            if player.isResolving {
                ProgressView()
            } else if player.isPlaying {
                Image(systemName: "waveform")
                    .foregroundStyle(accent)
                    .symbolEffect(.variableColor.iterative)
            } else if player.errorKey != nil {
                Image(systemName: "exclamationmark.circle")
                    .foregroundStyle(player.themeAmber)
            } else {
                Image(systemName: "speaker.wave.2.fill")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 24, height: 24)
    }
}

/// Yingxia `MusicTrackRow`'s download slot
/// (App/MusicView.swift:498-503, App/DownloadsView.swift:1468-1482):
/// the slot is always reserved (`DownloadState.size * 1.2` —
/// 13 * 1.2 on iOS, where `DownloadMetrics.thumb` is 46, so
/// `DownloadState.size` is 13, not 24), and a finished download
/// shows the accent `arrow.down.circle.fill`. This plugin's store
/// holds finished files only, so there is no in-progress state.
private struct RowDownloadMark: View {
    let downloaded: Bool
    let accent: Color

    var body: some View {
        Group {
            if downloaded {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(accent)
                    .accessibilityLabel(L.string("downloads.cached"))
            }
        }
        .frame(width: 13 * 1.2)
    }
}

/// Yingxia `MusicTrackRow`'s context menu
/// (App/MusicView.swift:536-556), in its order: like, play next,
/// add to up next, add to playlist, go to artist, go to album,
/// play MV, download, then the destructive remove — from recent
/// plays, or from the playlist. Export is left out on purpose:
/// Yingxia only passes it on the downloads page. Play MV follows
/// the search page's rule (the player only plays the MV of the
/// current track, so a non-playing row starts playing first and
/// its MV opens once the track is current).
private struct TrackRowMenu: View {
    let viewModel: AlohaViewModel
    let track: PlaylistTrack
    /// Play this track, in its own list.
    let play: () -> Void
    var removeFromHistory: (() -> Void)?
    var removeFromPlaylist: (() -> Void)?

    var body: some View {
        Button {
            Task { await viewModel.toggleLike(track: track) }
        } label: {
            Label(
                L.string(viewModel.isLikedSync(track: track) ? "favorites.unlike" : "favorites.like"),
                systemImage: viewModel.isLikedSync(track: track) ? "heart.slash" : "heart")
        }
        Button {
            viewModel.player.playNext(track: track)
        } label: {
            Label(L.string("search.playNext"), systemImage: "text.line.first.and.arrowtriangle.forward")
        }
        Button {
            viewModel.player.enqueue(track: track)
        } label: {
            Label(L.string("search.enqueue"), systemImage: "text.line.last.and.arrowtriangle.forward")
        }
        Button {
            viewModel.addToPlaylistTrack = track
        } label: {
            Label(L.string("search.addToPlaylist"), systemImage: "text.badge.plus")
        }
        if let artist = track.artist, !artist.isEmpty {
            Button {
                viewModel.artistDestination = artist
            } label: {
                Label(L.string("artist.viewArtist"), systemImage: "music.mic")
            }
        }
        if MusicAlbumLookup.canLook(track) {
            Button {
                Task { await viewModel.openAlbum(for: track) }
            } label: {
                Label(L.string("collection.viewAlbum"), systemImage: "square.stack")
            }
        }
        Button {
            playMusicVideo()
        } label: {
            Label(L.string("search.playMV"), systemImage: "music.note.tv")
        }
        Divider()
        Button {
            Task { await viewModel.player.download(track: track) }
        } label: {
            Label(L.string("search.download"), systemImage: "arrow.down.to.line")
        }
        if let removeFromHistory {
            Divider()
            Button(role: .destructive, action: removeFromHistory) {
                Label(L.string("history.removeFromHistory"), systemImage: "minus.circle")
            }
        }
        if let removeFromPlaylist {
            Divider()
            Button(role: .destructive, action: removeFromPlaylist) {
                Label(L.string("tracklist.removeFromPlaylist"), systemImage: "minus.circle")
            }
        }
    }

    private func playMusicVideo() {
        let player = viewModel.player
        if player.currentTrack?.videoId == track.videoId {
            player.openMusicVideo()
            return
        }
        play()
        Task {
            try? await Task.sleep(for: .milliseconds(800))
            if player.currentTrack?.videoId == track.videoId {
                player.openMusicVideo()
            }
        }
    }
}

/// Yingxia `StateTone.neutral` ink (App/StateViews.swift:21-27):
/// a fixed deep blue, light and dark — the symbol colour on an
/// empty state's glass disc.
private let stateToneInk = Color(
    light: Color(red: 0.20, green: 0.36, blue: 0.88),
    dark: Color(red: 0.62, green: 0.84, blue: 1.0))

/// Yingxia `StateTone.neutral` tint (App/StateViews.swift:15-20):
/// `Brand.cyan` — the theme's first decor colour, else the
/// standard cyan — the faint tint of an empty state's disc.
/// Delegates to `PluginSettings.themeCyan` (the same decor[0]
/// computation, `ColorThemes.swift:421-427`).
private func stateToneTint(settings: PluginSettings) -> Color {
    settings.themeCyan
}

/// Yingxia `StateArt` (App/StateViews.swift:33-45): a symbol on a
/// Liquid Glass disc tinted with the tone's colour. `size` is the
/// page scale (96) or the section scale (76) —
/// `StateMessage.art` (StateViews.swift:68-80).
private struct StateArtDisc: View {
    let symbol: String
    let size: CGFloat
    let tint: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.4, weight: .semibold))
            .foregroundStyle(stateToneInk)
            .frame(width: size, height: size)
            .glassSurface(.regular.tint(tint.opacity(0.08)), in: Circle())
            .accessibilityHidden(true)
    }
}

// MARK: - Track list

struct TrackListView: View {
    let playlist: SavedPlaylist
    @ObservedObject var viewModel: AlohaViewModel
    /// The player is read directly, like in the home view: the
    /// playing indicator (waveform / resolving spinner) must update
    /// when the player changes, not only when the list re-renders.
    /// (1.0.45) Plain `let`: the player is `@Observable` now, so
    /// reads in `body` track without `@ObservedObject`.
    private let player: PlayerViewModel
    /// The downloads store is observed directly so a downloaded
    /// track's mark appears as soon as the download lands.
    @ObservedObject private var downloadsStore: DownloadsStore
    /// Several songs at once (G3, Yingxia `MusicPlaylistView.picker`,
    /// `MusicPlaylistViews.swift:224-231`, HEAD 1e1ac37): the shared
    /// `MusicSongPicker` in the `.playlist` context, so picked songs
    /// can be added, moved, queued, liked or removed together.
    @State private var picker: MusicSongPicker
    /// Delete confirmation (G4, Yingxia `MusicPlaylistView`, `:296-304`).
    @State private var deleting = false
    /// The playlist's own photo (G1, Yingxia #3552): asked for here,
    /// redrawn by bumping `artworkRevision`.
    @State private var choosingPhoto = false
    @State private var artworkRevision = 0
    @State private var pickedPhoto: PhotosPickerItem?
    /// Narrows a long playlist by title, artist or album
    /// (1.0.116, Yingxia `MusicPlaylistView.filter`,
    /// `App/MusicPlaylistViews.swift:235-237`, HEAD c54e6c7,
    /// #5795), as Liked Songs does.
    @State private var filter = ""
    @Environment(\.dismiss) private var dismiss

    init(playlist: SavedPlaylist, viewModel: AlohaViewModel) {
        self.playlist = playlist
        self.viewModel = viewModel
        self.player = viewModel.player
        _downloadsStore = ObservedObject(wrappedValue: viewModel.downloadsStore)
        _picker = State(initialValue: MusicSongPicker(.playlist(playlist.playlistId)))
    }

    /// The list as saved right now: after a background sync the
    /// view model's copy is the fresh one, while the `playlist`
    /// this view was created with is the old snapshot.
    private var currentPlaylist: SavedPlaylist {
        viewModel.playlists.first(where: { $0.playlistId == playlist.playlistId }) ?? playlist
    }

    /// The songs the filter leaves showing (1.0.116, Yingxia
    /// `shown`, `App/MusicPlaylistViews.swift:255-256`): every
    /// word of the query must appear in the title, the album or
    /// the artist (Yingxia `MusicTrack.matches`,
    /// `Sources/TVCore/MusicModels.swift:94-100`), spelled with
    /// the same normalising the liked page uses.
    private var shownTracks: [PlaylistTrack] {
        let tracks = currentPlaylist.tracks
        let text = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return tracks }
        let words = SourcedSearch.normalize(text).split(separator: " ").map(String.init)
        guard !words.isEmpty else { return tracks }
        return tracks.filter { track in
            let haystack = [
                SourcedSearch.normalize(track.title),
                track.album.map { SourcedSearch.normalize($0) } ?? "",
                track.artist.map { SourcedSearch.normalize($0) } ?? "",
            ].joined(separator: " ")
            return words.allSatisfy { haystack.contains($0) }
        }
    }

    var body: some View {
        // Split into one section per computed view (Build #263:
        // one giant List expression is the shape that made the
        // compiler give up type-checking `homeSections`).
        List {
            artworkSection
            playlistHeaderSection
            noteSections
            emptyStateSection
            tracksSection
        }
        // The theme canvas (1.0.39, Yingxia `screenBackdrop`):
        // this page never had one — a bare List, so it drew the
        // system grouped background with the tracks in a white
        // inset card and showed no theme at all, while the
        // other pages showed the canvas (Jack 2026-12-08 15:39
        // HST). The frame is Yingxia's `screenBackdrop`
        // itself, which sizes the canvas to the whole page.
        // The rows are cleared on each row / ForEach, not on
        // the List or the Section: a List-level
        // `.listRowBackground` never reaches the rows, and a
        // Section-level one was rejected by CI plugin-ios
        // (Build #255, fixed 1.0.40). Yingxia's equivalent
        // track-list page is its collection page, a ScrollView
        // + LazyVStack on the canvas (`MusicCollectionView`,
        // MusicView.swift:854), rows with no separators.
        .listStyle(.plain)
        // (1.0.47) Yingxia's sections sit 2pt apart
        // (`MusicLayout.rowSpacing`, `MusicView.swift:387`): the
        // List default put ~37pt between the header section and
        // the first track. With the header's 20pt bottom padding,
        // the 2pt section spacing and the first row's 1pt top
        // inset, header to first row is 20 + 2 + 1 + 6 = 29pt
        // (Yingxia: 20 + 2 + 6 = 28pt).
        .listSectionSpacing(2)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ThemeBackdrop(settings: viewModel.settingsStore.settings) }
        .navigationTitle(currentPlaylist.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        // (1.0.54) Yingxia `musicPlayerInset`: this page carries its own strip inset.
        .alohaPlayerInset(player: viewModel.player, contentGap: 16)
        // (1.0.116) The filter field (Yingxia
        // `.musicOwnSearch(text:prompt:)`,
        // `App/MusicPlaylistViews.swift:288-291`): the same
        // pinned glass field the library pages use.
        .musicOwnSearch(text: $filter, prompt: L.string("tracklist.searchSongs"))
        // (1.0.99) The picker bar (G3, Yingxia `.musicPickerBar`, `MusicSongPicker.swift:234-268`):
        // pinned to the bottom while the list is in edit mode, above the mini player strip.
        .musicPickerBar(picker, tracks: shownTracks, viewModel: viewModel, player: player)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await viewModel.refresh(currentPlaylist) }
                } label: {
                    Label(L.string("home.refresh"), systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                        .glassCircleButton()
                }
            }
        }
        .onAppear {
            Task { await viewModel.autoSyncIfNeeded(playlist) }
        }
        // Delete, from the header's More menu (G4, Yingxia
        // `MusicPlaylistView`, `MusicPlaylistViews.swift:296-304`,
        // HEAD 1e1ac37): asked again, then deleted and dismissed.
        .confirmationDialog(
            String(format: L.string("tracklist.deleteConfirm"), currentPlaylist.displayTitle),
            isPresented: $deleting,
            titleVisibility: .visible
        ) {
            Button(L.string("tracklist.deletePlaylist"), role: .destructive) {
                viewModel.delete(currentPlaylist)
                dismiss()
            }
            Button(L.string("home.renameCancel"), role: .cancel) {}
        }
        // The playlist's own photo (G1, Yingxia `MusicPlaylistView`,
        // `MusicPlaylistViews.swift:312-328`): the photo picker asks
        // for an image; `prepare` makes it a ≤512px JPEG, then it is
        // saved as the list's photo and the page redraws.
        .photosPicker(isPresented: $choosingPhoto, selection: $pickedPhoto, matching: .images)
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let jpeg = MusicPlaylistArtwork.prepare(data) {
                    try? MusicPlaylistArtwork.save(jpeg, id: currentPlaylist.playlistId, directory: viewModel.context.storage.dataDirectory)
                    artworkRevision += 1
                    viewModel.artworkRevision += 1
                }
                pickedPhoto = nil
            }
        }
    }

    /// The playlist's own photo (G1, Yingxia `MusicPlaylistView`,
    /// `MusicPlaylistViews.swift:239-241`, HEAD 1e1ac37): a photo
    /// the listener gave the list leads the page; without one the
    /// page stays as it was.
    @ViewBuilder private var artworkSection: some View {
        if MusicPlaylistArtwork.exists(id: currentPlaylist.playlistId, directory: viewModel.context.storage.dataDirectory) {
            Section {
                PlaylistArtwork(playlistId: currentPlaylist.playlistId, directory: viewModel.context.storage.dataDirectory, size: 72, revision: artworkRevision + viewModel.artworkRevision) {
                    if let cover = currentPlaylist.tracks.first?.coverURL {
                        CachedCoverImage(url: cover) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Color.secondary.opacity(0.2)
                        }
                        .frame(width: 72, height: 72)
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                    } else {
                        Image(systemName: "music.note.list")
                            .frame(width: 72, height: 72)
                            .background(Color.secondary.opacity(0.2))
                            .clipShape(RoundedRectangle(cornerRadius: 9))
                    }
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
    }

    /// Whether the list has its own photo (G1): the More menu's
    /// photo item reads "Change Image…" when it does, "Choose
    /// Image…" when it does not, and offers Remove only then.
    private var hasCustomPhoto: Bool {
        MusicPlaylistArtwork.exists(id: currentPlaylist.playlistId, directory: viewModel.context.storage.dataDirectory)
    }

    /// Yingxia `MusicPlaylistView.header`
    /// (App/MusicPlaylistViews.swift:263-296): the count line,
    /// then Play / Shuffle / More in a fixed-size row, the whole
    /// row disabled while the list is empty; the header sits 20pt
    /// above the tracks.
    private var playlistHeaderSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                Text(String(format: L.string("tracklist.header"), currentPlaylist.tracks.count))
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    // (1.0.99, G4) Yingxia `MusicPlaylistView.header`
                    // (`MusicPlaylistViews.swift:280-283`, HEAD 1e1ac37):
                    // only Play and Shuffle are disabled while the
                    // list is empty — the More menu (Rename, photo,
                    // Delete) stays usable on an empty list. The old
                    // `.disabled` sat on the whole HStack, so an empty
                    // list could not be renamed or deleted from its
                    // own page.
                    Group {
                        Button {
                            player.play(playlist: currentPlaylist, at: 0, savedPlaylist: currentPlaylist)
                        } label: {
                            ControlButtonLabel(title: L.string("collection.play"), systemImage: "play.fill")
                        }
                        // (1.0.52) Yingxia `.controlButton(prominent:)`
                        // fills with `Brand.accent` (`GlassKit.swift:2181-2182`):
                        // the untinted default here is the system accent, so
                        // under a colour theme this Play button filled blue
                        // while the same button on the collection page filled
                        // the theme colour (`MusicCollectionView.swift:133`).
                        .buttonStyle(GlassButtonStyle(prominent: true, tint: viewModel.settingsStore.settings.themeAccent))
                        Button {
                            player.playShuffled(playlist: currentPlaylist, savedPlaylist: currentPlaylist)
                        } label: {
                            ControlButtonLabel(title: L.string("collection.shuffle"), systemImage: "shuffle")
                        }
                        .buttonStyle(GlassButtonStyle())
                    }
                    .disabled(currentPlaylist.tracks.isEmpty)
                    // (1.0.116) Caches the whole playlist, as an
                    // album's page does (Yingxia
                    // `MusicDownloadButton(tracks:)`,
                    // `App/MusicPlaylistViews.swift:374-375`,
                    // HEAD c54e6c7, #5800): icon-only "Cache"
                    // (`arrow.down.circle`) until every song is
                    // saved or on its way, "Caching" (dotted
                    // circle) while they run, "Cached"
                    // (`checkmark.circle`) once every song is
                    // saved; disabled while empty or queued
                    // (Yingxia `MusicDownloadButton`,
                    // `App/MusicDownloadsView.swift:513-538`).
                    // No collection is recorded — Yingxia passes
                    // none from this page, so `kept` is true.
                    Button {
                        downloadAll()
                    } label: {
                        Label(downloadButton.label, systemImage: downloadButton.systemImage)
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(GlassButtonStyle())
                    .disabled(downloadButton.disabled)
                    .accessibilityLabel(downloadButton.label)
                    Menu {
                        Button {
                            player.enqueue(tracks: currentPlaylist.tracks)
                        } label: {
                            Label(L.string("search.enqueue"), systemImage: "text.line.last.and.arrowtriangle.forward")
                        }
                        .disabled(currentPlaylist.tracks.isEmpty)
                        Button {
                            // (1.0.99, G5) The new name is asked for
                            // at the root (`MusicPlaylistPrompt`),
                            // not by an alert on this page.
                            viewModel.playlistPrompt = MusicPlaylistPrompt(.rename(currentPlaylist.playlistId))
                        } label: {
                            Label(L.string("home.rename"), systemImage: "pencil")
                        }
                        // (1.0.99) The playlist's own photo (G1, Yingxia #3552,
                        // `MusicPlaylistViews.swift:289-299`): asked for as the reader
                        // asks for its background.
                        Divider()
                        Button { choosingPhoto = true } label: {
                            Label(L.string(hasCustomPhoto ? "playlist.changeImage" : "playlist.chooseImage"), systemImage: "photo")
                        }
                        if hasCustomPhoto {
                            Button(role: .destructive) {
                                MusicPlaylistArtwork.remove(id: currentPlaylist.playlistId, directory: viewModel.context.storage.dataDirectory)
                                artworkRevision += 1
                                viewModel.artworkRevision += 1
                            } label: {
                                Label(L.string("playlist.removeImage"), systemImage: "trash")
                            }
                        }
                        Divider()
                        Button(role: .destructive) { deleting = true } label: {
                            Label(L.string("tracklist.deletePlaylist"), systemImage: "trash")
                        }
                    } label: {
                        Label(L.string("player.more"), systemImage: "ellipsis")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(GlassButtonStyle())
                    // (1.0.99) Select (G3, Yingxia `MusicPlaylistView.header`,
                    // `MusicPlaylistViews.swift:296-304`): only while the list has
                    // songs and the picker is not already open.
                    if !currentPlaylist.tracks.isEmpty, !picker.active {
                        MusicSelectButton(picker: picker)
                            .labelStyle(.iconOnly)
                            .buttonStyle(GlassButtonStyle())
                    }
                }
                // NO `.fixedSize()` here (1.0.44): Yingxia's header
                // (`MusicPlaylistView.header`,
                // `App/MusicPlaylistViews.swift:373-425`, HEAD
                // 5b02de4) has it, but Yingxia's page is a
                // ScrollView — its row proposes the full page
                // width. This page is a List, and under
                // `.fixedSize()` the Liquid Glass buttons measured
                // their labels at ~zero width (see the liked
                // page's header in FavoritesView.swift for the
                // full story: text wrapped one character per line
                // and vanished, leaving tall icon-only ovals).
                // Without it the HStack takes its ideal width from
                // the row's finite proposal — and under the Duo
                // side rail that proposal compressed Shuffle to
                // "随…" (Jack 2026-12-11). Since 1.0.130 the
                // label text itself is fixed-width
                // (`ControlButtonLabel`), so Play / Shuffle never
                // truncate and the row extends into the trailing
                // inset, as Yingxia's fixed-size row does.
            }
            .padding(.bottom, 20)
            // (1.0.47) The header row's own insets are 0 vertical
            // (they must not add to the 20) and 16 horizontal, so it
            // lines up with the 16-inset track rows below it.
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    /// The header Download button's label, icon and disabled
    /// state — Yingxia `MusicDownloadButton`
    /// (`App/MusicDownloadsView.swift:513-538`, HEAD c54e6c7)
    /// with no collection: `queued` is every song saved or on
    /// its way with none failed; `done` is every song saved.
    /// Cached and Caching disable the button, as does an empty
    /// list; Cache does not. The per-track lookup is the
    /// collection page's (`MusicCollectionView`): the store
    /// plus the queue, counting a pre-1.0.90 record whose file
    /// is on disk as saved.
    private var downloadButton: (label: String, systemImage: String, disabled: Bool) {
        let tracks = currentPlaylist.tracks
        var allSaved = true
        var allAccounted = true
        var anyFailed = false
        for track in tracks {
            if isSaved(track) { continue }
            allSaved = false
            if let item = player.downloadQueue?.item(id: track.videoId) {
                if item.status == .failed { anyFailed = true }
            } else {
                allAccounted = false
            }
        }
        let queued = !tracks.isEmpty && allAccounted && !anyFailed
        let done = queued && allSaved
        if done { return (L.string("downloads.cached"), "checkmark.circle", true) }
        if queued { return (L.string("downloads.caching"), "arrow.down.circle.dotted", true) }
        return (L.string("collection.download"), "arrow.down.circle", tracks.isEmpty)
    }

    private func isSaved(_ track: PlaylistTrack) -> Bool {
        if downloadsStore.localFileURL(for: track) != nil { return true }
        guard let saved = downloadsStore.tracks.first(where: { $0.id == track.videoId }) else { return false }
        return FileManager.default.fileExists(atPath: downloadsStore.fileURL(for: saved).path)
    }

    /// Enqueue every track not saved yet, in order (Yingxia
    /// `MusicDownloadLibrary.download(_:from:)` with no
    /// collection): already-saved songs are skipped, failed and
    /// paused ones are tried again by `download(track:)` itself.
    private func downloadAll() {
        let tracks = currentPlaylist.tracks
        Task {
            for track in tracks {
                guard !isSaved(track) else { continue }
                await player.download(track: track)
            }
        }
    }

    /// The plugin's own list notes (incomplete / Spotify /
    /// sourced), kept after the header.
    @ViewBuilder private var noteSections: some View {
        if !currentPlaylist.isComplete {
            Section {
                Label(L.string("tracklist.incompleteNote"), systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
        if currentPlaylist.effectiveSource == .spotify {
            Section {
                Label(L.string("tracklist.spotifyNote"), systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
        // Sourced playlists (QQ / NetEase / Kuwo / Migu / ext)
        // come from search results, not from a pasted link, so
        // they show a note. A `switch` with a `break`-only case
        // is not allowed inside a ViewBuilder — it makes the
        // compiler fail with "failed to produce diagnostic for
        // expression" — so this is a plain `if`.
        if [.qq, .netease, .kuwo, .migu, .ext].contains(currentPlaylist.effectiveSource) {
            Section {
                Label(L.string("tracklist.sourceNote"), systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
    }

    /// Yingxia `MusicPlaylistView` empty state
    /// (App/MusicPlaylistViews.swift:200-203): "No Songs Yet" at
    /// `EmptyResults` section scale.
    @ViewBuilder private var emptyStateSection: some View {
        // (1.0.116) Filtered to nothing is its own empty state
        // (Yingxia `App/MusicPlaylistViews.swift:270-274`):
        // "No Matching Songs" with a magnifying glass, no
        // message.
        if currentPlaylist.tracks.isEmpty || shownTracks.isEmpty {
            let noSongs = currentPlaylist.tracks.isEmpty
            Section {
                VStack(spacing: 16) {
                    StateArtDisc(
                        symbol: noSongs ? "music.note.list" : "magnifyingglass",
                        size: 76,
                        tint: stateToneTint(settings: viewModel.settingsStore.settings)
                    )
                    .padding(.bottom, 16 * 0.35)
                    VStack(spacing: 16 * 0.4) {
                        Text(L.string(noSongs ? "tracklist.noSongs" : "favorites.noMatchingSongs"))
                            .font(.system(size: 20, weight: .semibold))
                        if noSongs {
                            Text(L.string("tracklist.noSongsMessage"))
                                .font(.system(size: 15))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
                .padding(.horizontal, 16)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
    }

    private var tracksSection: some View {
        Section {
            // (1.0.116) The rows are the filtered songs, but the
            // whole playlist stays the queue (Yingxia
            // `App/MusicPlaylistViews.swift:275-282`): playing a
            // song found by searching goes on to its neighbours
            // in the playlist, so the play index is looked up in
            // the full list.
            ForEach(shownTracks) { track in
                let index = currentPlaylist.tracks.firstIndex(where: { $0.id == track.id }) ?? 0
                // (1.0.99) The shared row (G3, Yingxia `MusicPlaylistView`,
                // `MusicPlaylistViews.swift:287-289`, HEAD 1e1ac37): the row itself is the
                // Button — a tap picks while the edit mode is on, and plays otherwise —
                // with the download slot, activity mark and tappable heart, as on every
                // other list. The hand-rolled row copy is deleted.
                MusicTrackRow(track: track, viewModel: viewModel,
                              downloadedMark: downloadsStore.tracks.contains { $0.id == track.videoId },
                              picker: picker, pickable: shownTracks) {
                    player.play(playlist: currentPlaylist, at: index, savedPlaylist: currentPlaylist)
                }
                    .contentShape(Rectangle())
                    .contextMenu {
                        TrackRowMenu(
                            viewModel: viewModel,
                            track: track,
                            play: { player.play(playlist: currentPlaylist, at: index, savedPlaylist: currentPlaylist) },
                            removeFromPlaylist: {
                                Task { await viewModel.removeTrack(track, from: currentPlaylist) }
                            }
                        )
                    }
            }
            // (1.0.47) Yingxia's row rhythm
            // (`MusicView.swift:387,521`): 2pt between rows, 6pt
            // above and below an unnumbered row, so cover to cover
            // is 6 + 2 + 6 = 14pt. A List stacks its rows at 0, so
            // each row takes 1pt of inset top and bottom
            // (6 + 1 + 1 + 6 = 14pt). Leading/trailing 16 is
            // `Layout.gutter`.
            .listRowInsets(EdgeInsets(top: 1, leading: 16, bottom: 1, trailing: 16))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }
}

// MARK: - Bottom strip (1.0.14)
//
// The strip pinned in-tab by each page's `.alohaPlayerInset`
// (back in 1.0.20 — 1.0.19 removed it to rely on the host's
// floating bar, but on Jack's device that bar never appeared,
// so there was no mini player at all; the host bar is now
// deliberately off, see AlohaModule). It observes the
// player itself, so it appears the moment a track starts.
// Compact width shows the 48pt capsule bar (1.0.47); regular width
// (the unfolded inner screen) shows Yingxia's
// `MusicNowPlaying` panel instead (MusicPlayerViews.swift).
// Tapping it opens Now Playing through the host-root
// presenter, so the covers still get the host window.
/// Yingxia `musicPlayerInset` (`App/MusicPlayerViews.swift:7-40`, GPL-3.0):
/// the mini bar lives IN the bottom safe-area inset of each page, so the
/// page's scrollable content ends above the bar instead of sliding under
/// it — the bar is never an overlay. Compact: the 56pt floating bar
/// (`MusicPlayerViews.swift:30`: `MusicMiniPlayer().frame(height: 56)`
/// + 8pt bottom padding); regular: the panel + 10pt bottom padding
/// (`:35`). Our compact bar is Yingxia's 48pt beside-the-tab-bar capsule
/// (`MusicMiniPlayer.swift:87-89`) + the same 8pt bottom padding, and our
/// panel keeps Yingxia's 10pt (`NowPlayingPanel`). The 16pt
/// `pageContainer` bottom gutter is only the gap between the last row
/// and the bar's top — it never was the bar clearance, and a static
/// 16pt against a 56pt bar is why 1.0.53's last rows still slid under
/// the bar on device (Jack 2026-12-09 00:34 HST). The gap lives in
/// `contentGap`, inside the conditional inset, so it exists only
/// while the bar is up (Jack 2026-12-09 00:43 HST: the spacing
/// appears only when the mini bar appears).
/// Applied per page, inside the NavigationStack — Yingxia calls it on
/// every music page (`MusicView.swift:176,792,907,967,1079,1253,1520`,
/// `MusicDownloadsView.swift:23,240`, ...). It must NOT be attached once
/// outside the stack: the module-root inset (1.0.20-1.0.53) never reached
/// the pages' safe area on device, so the root inset is gone and every
/// page carries its own. SettingsView is the exception: Yingxia's
/// settings page has no `musicPlayerInset` and no bottom margin
/// (`SettingsView.swift:300`, only `.contentMargins(.top, 14)` at
/// `:1583`), and ours is a host sheet the bar never shows on, so it
/// carries neither an inset nor a margin.
extension View {
    /// - `contentGap`: the gap between the last row and the bar's top, inside
    /// the conditional inset so it exists only while the bar is up. List pages
    /// pass 16 (Yingxia's `pageContainer` bottom gutter — they have no page
    /// padding); ScrollView pages pass 0 (their `.padding(16)` already
    /// provides it).
    func alohaPlayerInset(player: PlayerViewModel, contentGap: CGFloat = 0) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            if player.currentTrack != nil {
                VStack(spacing: 0) {
                    Color.clear.frame(height: contentGap)
                    PlayerStrip(player: player)
                }
            }
        }
    }
}

/// Marks the mini player as the place Now Playing zooms from, where it is shown full screen
/// (Yingxia `NowPlayingZoomSource`, `App/MusicNowPlayingScreen.swift:828-834`).
private struct NowPlayingZoomSourceModifier: ViewModifier {
    let zoom: Namespace.ID?
    func body(content: Content) -> some View {
        if #available(iOS 18, *), let zoom {
            content.matchedTransitionSource(id: "music.nowPlaying", in: zoom)
        } else {
            content
        }
    }
}

/// The zoom out of the mini player into Now Playing, on an iPhone on iOS 26 and later
/// (Yingxia `musicNowPlaying`, `App/MusicNowPlayingScreen.swift:627-640`). Unmatched, it falls back to the
/// default animation — safe.
private struct NowPlayingZoomDestinationModifier: ViewModifier {
    let zoom: Namespace.ID?
    func body(content: Content) -> some View {
        if #available(iOS 26, *), UIDevice.current.userInterfaceIdiom == .phone, let zoom {
            content.navigationTransition(.zoom(sourceID: "music.nowPlaying", in: zoom))
        } else {
            content
        }
    }
}

struct PlayerStrip: View {
    let player: PlayerViewModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// The live horizontal size class from the view's own window
    /// scene (1.0.60, Jack 2026-12-09 03:40 HST): the strip
    /// branches exactly like Yingxia — compact shows the 48pt
    /// capsule bar, regular shows the `NowPlayingPanel`
    /// (`MusicPlayerViews.swift:12,23,31-32` at the official
    /// release 36053c0: `@Environment(\.horizontalSizeClass)`,
    /// `if sizeClass == .compact` → `MusicMiniPlayer`, else
    /// `MusicNowPlaying`). The class comes from
    /// `LiveTraitsReader`, which reads the live window scene's
    /// `traitCollection` — Yingxia's `WatchPage.isLargeDisplay`
    /// pattern (`App/SitesView.swift:5385-5388` at 36053c0:
    /// "inside `onDisappear` after unfolding iPhone Duo,
    /// SwiftUI's `@Environment` on the removed view can still
    /// hold the outer display's compact size class (#1967,
    /// #1528, #2103)"). 1.0.17's GeometryReader width
    /// measurement (≥600pt → panel) was a workaround for that
    /// stale class, but it measured a frame after the strip
    /// appeared: with a stale compact class the strip first
    /// showed the 56pt bar, then flipped to the ~175pt panel
    /// once the width arrived — a late height change written
    /// into the page's bottom safe area, the candidate trigger
    /// for the home content push-off (unproven; needs Jack's
    /// device test). The trait report fires on
    /// `traitCollectionDidChange`, so the switch follows the
    /// live class instead of a post-layout width read. The
    /// `@Environment` class is only the fallback before the
    /// first report (nil = not reported yet, per
    /// `LiveScene.swift`).
    ///
    /// Behavior change vs 1.0.17, stated plainly (Jack
    /// approved the switch knowing this): outer landscape
    /// (left/right, 678pt) now shows the 48pt bar, not the
    /// panel — its horizontal size class is compact
    /// (LCDuoGeometry + audit, memory 2026-12-07: outer
    /// portrait compact H/regular V, outer landscape
    /// compact/compact, inner regular/regular; BUILD_LOG
    /// 1.0.45 already recorded that Yingxia's size-class
    /// rule shows the capsule there). The 1.0.17 ≥600pt rule
    /// showed the panel on outer landscape deliberately, as a
    /// stale-class workaround; with live traits that deviation
    /// from Yingxia is gone. The other five morphologies are
    /// unchanged: outer portrait (466pt, compact) bar, inner
    /// portrait (626/669pt, regular) panel, inner landscape
    /// left/right (951pt, regular) panel.
    @State private var liveHorizontal: UserInterfaceSizeClass?
    /// The zoom namespace for Now Playing (Yingxia `nowPlayingZoom`, `App/RootView.swift:82`): owned here,
    /// shared through the view model because the presenter lives in a separate host mount point.
    @Namespace private var zoom

    private var showsPanel: Bool {
        if let liveHorizontal { return liveHorizontal == .regular }
        return sizeClass == .regular
    }

    var body: some View {
        Group {
            if player.currentTrack != nil {
                if showsPanel {
                    NowPlayingPanel(player: player)
                        .modifier(NowPlayingZoomSourceModifier(zoom: player.zoomNamespace))
                } else {
                    PlayerBar(player: player)
                        .modifier(NowPlayingZoomSourceModifier(zoom: player.zoomNamespace))
                }
            }
        }
        .background {
            LiveTraitsReader { horizontal, _ in
                liveHorizontal = horizontal
            }
        }
        .onAppear { player.zoomNamespace = zoom }
    }
}

/// The host-root full-player presenter (1.0.19): the host
/// mounts `makeFullPlayerPresenter()` in its own root ZStack
/// (Gnoix ContentView, "独立隔离全屏音乐播放器承载器"),
/// so the covers presented here get the host window as
/// their container — the same place Yingxia presents Now
/// Playing from its app root. 1.0.14 put the covers on a
/// presenter like this but registered the provider in
/// `makeRootView`, after the host body had already evaluated
/// the presenter branch, so the presenter was never mounted
/// when the bar was first tappable. 1.0.19 registers at
/// plugin load (see AlohaModule / AlohaPluginEntry),
/// before the host's first body evaluation, so this presenter
/// is mounted from launch. The strip itself carries no covers
/// any more — one presenter, one place.
struct NowPlayingPresenter: View {
    /// (1.0.45) `@Bindable`: this presenter writes the
    /// presentation flags through `$player` bindings
    /// (`fullScreenCover`), which needs a bindable
    /// player now that it is `@Observable`.
    @Bindable var player: PlayerViewModel
    /// The home view model (1.0.114): Now Playing's menu holds
    /// the Add to Playlist submenu, which reads the playlists
    /// and asks the new-playlist prompt through it, as every
    /// other menu here does.
    let viewModel: AlohaViewModel

    var body: some View {
        Color.clear
            .fullScreenCover(isPresented: $player.nowPlayingPresented) {
                NowPlayingOpening(player: player, viewModel: viewModel)
                    .modifier(NowPlayingZoomDestinationModifier(zoom: player.zoomNamespace))
            }
            .fullScreenCover(isPresented: $player.videoPresented) {
                VideoPlayerView(player: player)
            }
    }
}

/// The big-screen bottom panel (1.0.14, ported from Yingxia's
/// `MusicNowPlaying` in App/MusicPlayerViews.swift, GPL-3.0):
/// 52pt cover, title + artist · queue position, the current
/// lyric line, the drag-seek progress row, and the format line;
/// the controls sit in the header row. Yingxia's numbers: inner
/// padding 14, `contentPanel(cornerRadius: 20)`, max width 1240
/// (`Layout.maxWidth`), outer gutter 16 (`Layout.gutter`) and
/// 10pt bottom. (1.0.48) The lyric line and the lyrics button
/// open the standalone lyrics sheet — Yingxia's `showsLyrics`
/// (`MusicPlayerViews.swift:135,157,258`) — NOT Now Playing
/// (that was this panel's bug, Jack's 1.0.47 report). Only the
/// cover/title tap opens Now Playing (Yingxia iOS,
/// `MusicPlayerViews.swift:92-101`). (1.0.47) The header's
/// last-but-one button is the video button when the track has
/// video, else the channels button opening the `ChannelsSheet`
/// — Yingxia's `MusicNowPlaying.controls`
/// (`MusicPlayerViews.swift:234-238`) shows exactly one of the
/// two, never neither.
struct NowPlayingPanel: View {
    let player: PlayerViewModel
    @State private var scrubbing: Double?
    @State private var scrubOrigin: (position: Double, x: CGFloat)?
    /// The channels sheet (1.0.47, Yingxia `showsChannels`):
    /// opened from the header's channels button when the track
    /// has no video.
    @State private var showsChannels = false
    /// The lyrics sheet (1.0.48, Yingxia `showsLyrics`,
    /// `MusicPlayerViews.swift:135`): opened from the header's
    /// lyrics button and from the lyric line — never Now Playing.
    @State private var showsLyrics = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Button { player.openNowPlaying() } label: {
                    HStack(spacing: 14) {
                        cover
                        VStack(alignment: .leading, spacing: 3) {
                            Text(player.currentTrack?.title ?? "")
                                .font(.headline)
                                .lineLimit(1)
                            Text(artistLine)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer(minLength: 8)
                panelControls
            }
            lyricLine
            progressRow
            statusLine
        }
        .padding(14)
        .contentPanel(cornerRadius: 20)
        .frame(maxWidth: 1240)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .sheet(isPresented: $showsChannels) { ChannelsSheet(player: player) }
        .sheet(isPresented: $showsLyrics) { LyricsSheetView(player: player) }
    }

    private var cover: some View {
        Group {
            // (1.0.81) A cached song's own cover file first —
            // Yingxia `PosterLoader`
            // (`App/GlassKit.swift:1471`).
            if let coverURL = player.currentTrack?.coverURL {
                SavedCoverImage(remote: coverURL, local: player.currentLocalCoverURL) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.secondary.opacity(0.2)
                }
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                Image(systemName: "music.note")
                    .frame(width: 52, height: 52)
                    .background(Color.secondary.opacity(0.2))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    private var artistLine: String {
        let artist = player.currentTrack?.displayArtist ?? L.string("player.unknownArtist")
        if let queue = player.queuePositionText {
            return artist + " · " + queue
        }
        return artist
    }

    private var panelControls: some View {
        HStack(spacing: 8) {
            if (player.queue?.tracks.count ?? 0) > 1 {
                Button { player.previousTrack() } label: {
                    Image(systemName: "backward.fill").frame(width: 22)
                }
                .buttonStyle(GlassButtonStyle())
                .accessibilityLabel(L.string("player.previous"))
            }
            if player.errorKey != nil {
                Button { player.retryCurrentTrack() } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 22)
                }
                .buttonStyle(GlassButtonStyle(prominent: true, tint: player.themeAccent))
                .accessibilityLabel(L.string("player.retry"))
            } else {
                Button { player.togglePlayPause() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").frame(width: 22)
                }
                .buttonStyle(GlassButtonStyle(prominent: true, tint: player.themeAccent))
                .disabled(player.isResolving)
                .accessibilityLabel(L.string(player.isPlaying ? "player.pause" : "player.play"))
            }
            if (player.queue?.tracks.count ?? 0) > 1 {
                Button { player.nextTrack() } label: {
                    Image(systemName: "forward.fill").frame(width: 22)
                }
                .buttonStyle(GlassButtonStyle())
                .disabled(player.queue?.hasNext != true)
                .accessibilityLabel(L.string("player.next"))
            }
            // (1.0.48) Yingxia `MusicNowPlaying.controls`
            // (`MusicPlayerViews.swift:258`): the lyrics button
            // opens the lyrics sheet (`showsLyrics = true`), not
            // Now Playing — that was this button's bug (Jack's
            // 1.0.47 report: it entered the player instead of
            // popping the lyrics window).
            Button { showsLyrics = true } label: {
                Image(systemName: "quote.bubble").frame(width: 22)
            }
            .buttonStyle(GlassButtonStyle())
            .accessibilityLabel(L.string("lyrics.title"))
            if player.showsVideoAction {
                Button { player.openVideoPlayer() } label: {
                    Image(systemName: "play.rectangle").frame(width: 22)
                }
                .buttonStyle(GlassButtonStyle())
                .accessibilityLabel(L.string("nowplaying.playMV"))
            } else {
                // Yingxia `MusicNowPlaying.controls`
                // (`MusicPlayerViews.swift:234-238`): a track with
                // no video stream gets the channels button instead
                // (the `ChannelsSheet`, Yingxia
                // `MusicChannelsView`, `MusicPlayerViews.swift:468`).
                Button { showsChannels = true } label: {
                    Image(systemName: "antenna.radiowaves.left.and.right").frame(width: 22)
                }
                .buttonStyle(GlassButtonStyle())
                .accessibilityLabel(L.string("nowplaying.menu.channels"))
            }
            Button { player.stop() } label: {
                Image(systemName: "xmark").frame(width: 22)
            }
            .buttonStyle(GlassButtonStyle())
            .accessibilityLabel(L.string("player.stop"))
        }
        .labelStyle(.iconOnly)
    }

    /// The line being sung, shown as it changes (Yingxia's
    /// `lyricLine`): only when the loaded lyric has timings.
    /// (1.0.102) With Show Next Line on, the line coming under
    /// it shows too (Yingxia `MusicPlayerViews.swift:155-176`,
    /// `#4848`): the current line at 15pt medium in the look's
    /// sung colour (or `.subheadline` medium at the standard
    /// look), the next at 13pt regular in the look's other-lines
    /// colour (or secondary), `2 * lineSpacing` apart.
    @ViewBuilder private var lyricLine: some View {
        if let store = player.lyricsStore,
           let lyrics = store.lyrics,
           lyrics.lines.contains(where: { $0.time > 0 }) {
            let look = LyricsLook.shared
            let shown = lyrics.preview(current: store.lineIndex(at: player.currentTime + store.timeOffset),
                                       showsNext: look.showsNextLine)
            if shown.current != nil || shown.next != nil {
                // (1.0.48) Yingxia `MusicNowPlaying.lyricLine`
                // (`MusicPlayerViews.swift:157`): the lyric line
                // opens the lyrics sheet too, not Now Playing.
                Button { showsLyrics = true } label: {
                    VStack(alignment: .leading, spacing: 2 * look.lineSpacing) {
                        if let index = shown.current {
                            Text(store.displayText(lyrics.lines[index].text))
                                .font(look.face == .standard && look.scale == 1
                                      ? .subheadline.weight(.medium)
                                      : look.font(size: 15 * look.scale, weight: .medium))
                                .foregroundStyle(look.sung(.primary))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(index)
                                .transition(.opacity)
                        }
                        if let next = shown.next {
                            Text(store.displayText(lyrics.lines[next].text))
                                .font(look.font(size: 13 * look.scale, weight: .regular))
                                .foregroundStyle(look.upcomingOverride.map { Color($0) } ?? .secondary)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id("next-\(next)")
                                .transition(.opacity)
                        }
                    }
                }
                .buttonStyle(.plain)
                .animation(.easeInOut(duration: 0.25), value: shown.current)
            }
        }
    }

    /// Elapsed time, the 8pt capsule drag-seek bar (drag from the
    /// origin, tap to jump — Yingxia's `progress`, the same
    /// gesture as our `SeekBar`), total time.
    private var progressRow: some View {
        let total = max(player.duration, 1)
        let position = scrubbing ?? min(player.currentTime, total)
        return HStack(spacing: 10) {
            Text(formatTime(position))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            GeometryReader { proxy in
                let width = proxy.size.width
                let fraction = total > 0 ? min(1, max(0, position / total)) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(player.themeAccent)
                        .frame(width: max(0, width * CGFloat(fraction)))
                }
                .frame(height: 8)
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard player.duration > 0, width > 0 else { return }
                        let start = scrubOrigin ?? (position, value.startLocation.x)
                        scrubOrigin = start
                        scrubbing = min(max(0, start.position + Double((value.location.x - start.x) / width) * total), total)
                    }
                    .onEnded { value in
                        defer { scrubbing = nil; scrubOrigin = nil }
                        guard player.duration > 0, width > 0 else { return }
                        let tapped = hypot(value.translation.width, value.translation.height) < 6
                        let target = tapped ? total * Double(min(max(0, value.startLocation.x / width), 1)) : (scrubbing ?? position)
                        player.seek(to: target)
                    })
            }
            .frame(height: 22)
            .opacity(player.currentTrack != nil && player.duration > 0 ? 1 : 0.5)
            .allowsHitTesting(player.currentTrack != nil && player.duration > 0)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L.string("player.scrubber"))
            .accessibilityValue(formatTime(position) + " / " + formatTime(total))
            .accessibilityAdjustableAction { direction in
                player.seek(to: min(max(0, player.currentTime + (direction == .increment ? 10 : -10)), total))
            }
            Text(player.duration > 0 ? formatTime(player.duration) : "--:--")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    /// Yingxia `MusicNowPlaying`'s bottom line
    /// (`MusicPlayerViews.swift:147-151, 155-182`): status and
    /// source share one line when they fit (`ViewThatFits`: an
    /// `HStack(spacing: 12)` with a spacer between them, else a
    /// `VStack` spacing 4). The status is always rendered — a
    /// failure in amber, resolving, the format actually read,
    /// else "Quality to be confirmed"
    /// (`nowplaying.qualityToBeConfirmed`; Yingxia's zh-Hans is
    /// "音质待确认"). The source is the playing channel's credit
    /// line (`.caption2` tertiary), shown only when that channel
    /// asks to be named and the track did not fail.
    private var statusLine: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { statusText; Spacer(minLength: 0); sourceText }
            VStack(alignment: .leading, spacing: 4) { statusText; sourceText }
        }
    }

    @ViewBuilder private var statusText: some View {
        if let errorKey = player.errorKey {
            Text(L.string(errorKey))
                .font(.caption.weight(.medium))
                .monospacedDigit()
                .lineLimit(2)
                .foregroundStyle(player.themeAmber)
        } else if player.isResolving {
            Text(L.string("nowplaying.resolving"))
                .font(.caption.weight(.medium))
                .monospacedDigit()
                .lineLimit(2)
                .foregroundStyle(.secondary)
        } else {
            // Yingxia `MusicPlayerViews.status` (`App/MusicPlayerViews.swift:185-205`): the format label, then
            // "· Lossy quality" (amber) and "· Length unconfirmed".
            HStack(spacing: 6) {
                Text(player.audioSourceLabel ?? L.string("nowplaying.qualityToBeConfirmed"))
                if player.currentDegraded {
                    Text("· " + L.string("nowplaying.lossyQuality"))
                        .foregroundStyle(player.themeAmber)
                }
                if player.isLengthUnconfirmed {
                    Text("· " + L.string("nowplaying.lengthUnconfirmed"))
                }
            }
            .font(.caption.weight(.medium))
            .monospacedDigit()
            .lineLimit(2)
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var sourceText: some View {
        if let credit = player.currentChannelCredit {
            Text(credit)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
    }
}

// MARK: - Mini player (spec §2)
//
// A 56pt capsule in real Liquid Glass on iOS 26
// (`.glassSurface(.regular.interactive(), in: Capsule())`, as
// in Yingxia's `MusicMiniPlayer`; ultraThinMaterial below iOS
// 26), rendered by the host above its tab bar (1.0.19 —
// `makeMiniPlayerView()`; the host reserves the 62pt bottom
// inset) — NOT iOS 26's tabViewBottomAccessory. Cover 34pt, title/artist,
// three 36pt buttons (play-pause / next / close). Tap the body
// opens Now Playing; a sideways swipe changes the song (left:
// next, right: previous), with the content following the finger
// and fading; past the ends of the queue it only gives a quarter.
// A long-press menu offers Stop only. No progress bar, no volume,
// no lyrics entry.

/// Yingxia's play/pause morph (MusicMiniPlayer): the symbol
/// cross-fades instead of swapping. The iOS 17 gate is gone:
/// the deployment target is iOS 17 since 1.0.41 (Jack
/// 2026-12-08 17:01 HST), so `.symbolEffect` is always there.
extension View {
    func playPauseSymbolTransition() -> some View {
        contentTransition(.symbolEffect(.replace))
    }
}

struct PlayerBar: View {
    let player: PlayerViewModel
    /// How far the cover and title follow a sideways swipe, which
    /// changes the song.
    @State private var swipe: CGFloat = 0

    var body: some View {
        HStack(spacing: 12) {
            // Track info.
            HStack(spacing: 12) {
                // (1.0.81) A cached song's own cover file first —
                // Yingxia `PosterLoader`
                // (`App/GlassKit.swift:1471`).
                if let cover = player.currentTrack?.coverURL {
                    SavedCoverImage(remote: cover, local: player.currentLocalCoverURL) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.secondary.opacity(0.2)
                    }
                    .frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    // The next song's cover fades in over this
                    // one, as in Music, rather than cutting to it.
                    .id(cover)
                    .transition(.opacity)
                } else {
                    Image(systemName: "music.note")
                        .frame(width: 34, height: 34)
                        .background(Color.secondary.opacity(0.2))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(player.currentTrack?.title ?? "")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if let errorKey = player.errorKey {
                        // Yingxia `MusicMiniPlayer` (`App/MusicMiniPlayer.swift:60-61`): plain
                        // amber text, no tap — the retry is the middle button, not this line.
                        // The colour stays the theme amber (1.0.36 approved).
                        Text(L.string(errorKey))
                            .font(.caption)
                            .foregroundStyle(player.themeAmber)
                            .lineLimit(1)
                    } else {
                        Text(player.currentTrack?.displayArtist ?? L.string("player.unknownArtist"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            // Swipe: the cover and title follow the finger and
            // fade; past the ends of the queue it only gives a
            // little (resistance), as in Yingxia.
            .offset(x: swipe)
            .opacity(1 - min(Double(abs(swipe)) / 120, 0.7))
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
            .animation(.easeInOut(duration: 0.35), value: player.currentCoverURL)

            Group {
                // Yingxia `MusicMiniPlayer` (`App/MusicMiniPlayer.swift:76-81`): failure
                // first (retry), then resolving-and-not-playing (spinner), then play/pause.
                if player.errorKey != nil {
                    Button {
                        player.retryCurrentTrack()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L.string("player.retry"))
                } else if player.isResolving, !player.isPlaying {
                    ProgressView()
                        .frame(width: 36, height: 36)
                } else {
                    Button {
                        player.togglePlayPause()
                    } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .playPauseSymbolTransition()
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L.string(player.isPlaying ? "player.pause" : "player.play"))
                }
                Button {
                    player.nextTrack()
                } label: {
                    Image(systemName: "forward.fill")
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(player.queue?.hasNext != true)
                // Closes the strip without opening Now Playing
                // first; playback stops (the resume point stays).
                Button {
                    player.stop()
                } label: {
                    Image(systemName: "xmark")
                        .font(.body)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .font(.title3)
        }
        // The bar's buttons stay separate accessibility elements (Yingxia `MusicMiniPlayer`,
        // `App/MusicMiniPlayer.swift:116`): the bar itself is one element containing its children, so VoiceOver
        // reads the song and the buttons, not the bar as a single opaque control.
        .accessibilityElement(children: .contain)
        // (1.0.47) 48pt, not 56pt: Yingxia's strip is a 48pt
        // capsule beside the minimized tab bar
        // (`MusicMiniPlayer.swift:87-89`) — "Beside the minimized
        // tab bar the strip is a 48 pt capsule: 14 pt in, the cover
        // sits clear of the round end". The 56pt frame was the
        // floating form (`MusicPlayerInset`, `MusicPlayerViews.swift:30`),
        // which is taller. Width stays the 16pt gutter on each
        // side: the accessory slot's width is system-determined
        // and Yingxia gives no number for it.
        .frame(height: 48)
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .glassSurface(.regular.interactive(), in: Capsule())
        // A tap anywhere on the strip opens Now Playing
        // (Yingxia `MusicMiniPlayer`, `App/MusicMiniPlayer.swift:96-98`:
        // `.contentShape(.rect)` + `onTapGesture` on the whole
        // strip — the buttons on it still take their own taps).
        .contentShape(.rect)
        .onTapGesture { player.openNowPlaying() }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        // A swipe across the strip changes the song: left for the
        // next, right for the one before.
        .simultaneousGesture(DragGesture(minimumDistance: 16)
            .onChanged { drag in
                let width = drag.translation.width
                guard abs(width) > abs(drag.translation.height) else { return }
                // Past the last song (or before the first) it only
                // gives a little.
                let canMove = width < 0 ? (player.queue?.hasNext == true) : (player.queue?.hasPrevious == true)
                swipe = canMove ? width : width / 4
            }
            .onEnded { drag in
                let width = drag.translation.width
                if abs(width) > 60, abs(width) > abs(drag.translation.height) * 2 {
                    if width < 0, player.queue?.hasNext == true {
                        player.nextTrack()
                    } else if width > 0, player.queue?.hasPrevious == true {
                        player.previousTrack()
                    }
                }
                withAnimation(.spring(duration: 0.3)) { swipe = 0 }
            })
        .contextMenu {
            Button(role: .destructive) { player.stop() } label: {
                Label(L.string("player.stop"), systemImage: "xmark")
            }
        }
        .accessibilityAction(named: Text(L.string("player.openNowPlaying"))) {
            player.openNowPlaying()
        }
        .accessibilityAction(named: Text(L.string("player.next"))) {
            player.nextTrack()
        }
        .accessibilityAction(named: Text(L.string("player.previous"))) {
            player.previousTrack()
        }
        .accessibilityAction(named: Text(L.string("player.stop"))) {
            player.stop()
        }
    }
}
