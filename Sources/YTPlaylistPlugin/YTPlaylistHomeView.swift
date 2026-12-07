import SwiftUI
import UIKit
import GnoixPluginKit

// MARK: - Home view
//
// Paste any public YouTube playlist link -> fetch its tracks -> save it
// into 收藏歌单 -> play the tracks one after another with AVPlayer.
// The tracks ARE the YouTube videos, and the audio is resolved from
// YouTube at play time. Search (QQ / NetEase catalogs) is an additional
// entry point: its results play through the music-source channels and
// can be saved into the same shelf as sourced playlists, which never
// auto-sync (there is no upstream list to re-fetch).
// All user-visible strings go through `L.string(_:)` (plugin bundle,
// zh-Hans + en); no hardcoded Chinese-only UI.

@MainActor
final class YTPlaylistViewModel: ObservableObject {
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
    let player: PlayerViewModel

    @Published var urlText = ""
    @Published var isAdding = false
    @Published var errorKey: String?
    @Published var playlists: [SavedPlaylist] = []
    @Published var refreshingPlaylistId: String?
    /// Recently played tracks (Phase 4), newest first. Reloaded
    /// whenever the player records a position.
    @Published var recentHistory: [PlaybackHistoryEntry] = []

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
        self.player = PlayerViewModel(settingsStore: settingsStore, subscription: subscription, lxSources: lxSources, favoritesStore: favoritesStore, extSources: extSources, historyStore: historyStore, healthStore: healthStore, lyricsStore: lyricsStore) { message in
            context.logger.log(message, level: .info, tag: "YTPlaylistPlugin")
        }
        // The player's own like toggle (Now Playing's menu) reloads
        // this view model's published favorites list.
        player.onFavoritesChanged = { [weak self] in
            Task { await self?.reloadFavorites() }
        }
        player.onHistoryChanged = { [weak self] in
            Task { await self?.reloadHistory() }
        }
        Task { await reload() }
        Task { await reloadFavorites() }
        Task { await reloadHistory() }
        // Refresh the channel subscription in the background (the
        // bundled snapshot covers the offline case).
        Task { await subscription.refresh() }
        // Warm the LX source sessions in the background, so imported
        // sources can resolve from the first track.
        Task { await lxSources.refresh() }
    }

    func reload() async {
        playlists = await store.loadAll()
    }

    func reloadFavorites() async {
        favorites = await favoritesStore.load()
    }

    /// Reload the published recent list from the history store.
    func reloadHistory() async {
        recentHistory = await historyStore.recent()
    }

    /// Play one recently played track (an ephemeral one-track
    /// playlist, never saved). Resume picks up where the track
    /// last stopped, when the setting is on.
    func playHistoryEntry(_ entry: PlaybackHistoryEntry) {
        let playlist = SavedPlaylist(
            playlistId: "history",
            title: L.string("history.title"),
            sourceInput: "",
            isComplete: true,
            tracks: [entry.track],
            source: entry.track.source
        )
        player.play(playlist: playlist, at: 0)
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
            title: L.string("favorites.title"),
            sourceInput: "",
            isComplete: true,
            tracks: favorites.tracks,
            source: favorites.tracks.first?.source
        )
        player.play(playlist: playlist, at: index)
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
            urlText = ""
            context.logger.log(
                "Added playlist \(playlist.playlistId): \(playlist.tracks.count) tracks",
                level: .info, tag: "YTPlaylistPlugin")
        } catch let error as PlaylistError {
            errorKey = error.localizationKey
            context.logger.log("Add playlist failed: \(error.localizedDescription)", level: .warn, tag: "YTPlaylistPlugin")
        } catch {
            errorKey = "playlist.error.network"
            context.logger.log("Add playlist failed: \(error.localizedDescription)", level: .warn, tag: "YTPlaylistPlugin")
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
        } catch let error as PlaylistError {
            if manual {
                errorKey = error.localizationKey
            } else {
                context.logger.log("Auto-sync failed for \(playlist.playlistId): \(error.localizedDescription)", level: .warn, tag: "YTPlaylistPlugin")
            }
        } catch {
            if manual {
                errorKey = "playlist.error.network"
            } else {
                context.logger.log("Auto-sync failed for \(playlist.playlistId): \(error.localizedDescription)", level: .warn, tag: "YTPlaylistPlugin")
            }
        }
    }

    /// Delete one playlist (the shelf card's context menu).
    func delete(_ playlist: SavedPlaylist) {
        Task {
            playlists = try await store.remove(playlistId: playlist.playlistId)
        }
    }

    /// Save search results as a sourced playlist in the 收藏歌单
    /// shelf. The source is the first track's platform (mixed
    /// results keep the first one as the list badge; each track
    /// still carries its own platform). Returns false when the
    /// save failed, so the search view can say so.
    @discardableResult
    func saveSourcedPlaylist(title: String, tracks: [PlaylistTrack]) async -> Bool {
        let playlist = SavedPlaylist(
            playlistId: "sourced-\(UUID().uuidString)",
            title: title,
            sourceInput: "",
            isComplete: true,
            tracks: tracks,
            source: tracks.first?.source
        )
        do {
            playlists = try await store.add(playlist)
            context.logger.log(
                "Saved sourced playlist \(playlist.playlistId): \(tracks.count) tracks",
                level: .info, tag: "YTPlaylistPlugin")
            return true
        } catch {
            context.logger.log("Save sourced playlist failed: \(error.localizedDescription)", level: .warn, tag: "YTPlaylistPlugin")
            return false
        }
    }
}

// MARK: - Module root view
//
// Owns the view model (and therefore the PlayerViewModel) for the
// whole module and pins the mini player (PlayerBar) to the bottom
// of the module with safeAreaInset — ABOVE the NavigationStack,
// not inside it. The 1.0.2 bug: the bar lived inside
// YTPlaylistHomeView's NavigationStack ZStack, so pushing any page
// (e.g. a track list) replaced it and the bar vanished while the
// music kept playing. Here it survives every navigation push, and
// the Now Playing fullScreenCover attached to it does too. The
// inset also keeps list content from scrolling underneath the bar.
struct YTPlaylistRootView: View {
    let context: GnoixModuleContext
    @StateObject private var viewModel: YTPlaylistViewModel
    @StateObject private var language = LanguageRefresh()
    /// The player is observed directly: its @Published changes
    /// (currentTrack, isPlaying, …) must re-render this view, or
    /// the mini player only appears after an unrelated re-render
    /// (e.g. tapping refresh) — the 1.0.1 bug.
    @ObservedObject private var player: PlayerViewModel

    init(context: GnoixModuleContext, settingsStore: PluginSettingsStore, subscription: CloudMusicSubscription, lxSources: LXSourceLibraryStore, extSources: ExtLibraryStore, healthStore: SourceHealthStore, historyStore: PlaybackHistoryStore, lyricsStore: LyricsStore) {
        self.context = context
        let vm = YTPlaylistViewModel(context: context, settingsStore: settingsStore, subscription: subscription, lxSources: lxSources, extSources: extSources, healthStore: healthStore, historyStore: historyStore, lyricsStore: lyricsStore)
        _viewModel = StateObject(wrappedValue: vm)
        _player = ObservedObject(wrappedValue: vm.player)
    }

    var body: some View {
        YTPlaylistHomeView(viewModel: viewModel)
            .safeAreaInset(edge: .bottom) {
                if player.currentTrack != nil {
                    PlayerBar(player: player)
                }
            }
            // Re-render when the host language changes (see Localization.swift).
            .id(language.tick)
            .onAppear {
                Task { await viewModel.autoSyncAllIfNeeded() }
            }
    }
}

struct YTPlaylistHomeView: View {
    /// Owned by YTPlaylistRootView; this view only reads it.
    @ObservedObject var viewModel: YTPlaylistViewModel

    init(viewModel: YTPlaylistViewModel) {
        self.viewModel = viewModel
    }

    var body: some View {
        NavigationStack {
            // The container width drives the shelf card size (see
            // below): ~42% of the width, capped, so the shelf fits
            // every Duo morphology with no fixed widths anywhere.
            GeometryReader { geo in
                List {
                    Section {
                        HStack {
                            TextField(L.string("home.urlPlaceholder"), text: $viewModel.urlText)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                            Button(L.string("home.paste")) { viewModel.pasteFromClipboard() }
                        }
                        Button {
                            Task { await viewModel.addPlaylist() }
                        } label: {
                            if viewModel.isAdding {
                                ProgressView(L.string("home.adding"))
                            } else {
                                Text(L.string("home.add"))
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .disabled(viewModel.isAdding || viewModel.urlText.isEmpty)
                        Text(L.string("home.hint"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } header: {
                        Text(L.string("home.addSection"))
                    }

                    if let errorKey = viewModel.errorKey {
                        Section {
                            Label(L.string(errorKey), systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.red)
                        }
                    }

                    // Search (QQ / NetEase catalogs) is an additional
                    // entry point next to pasting a playlist link —
                    // not a replacement for the shelf below. Browse
                    // (charts / recommended / new albums) and
                    // Favorites (liked songs and collections) live
                    // next to it.
                    Section {
                        NavigationLink {
                            MusicSearchView(viewModel: viewModel)
                        } label: {
                            Label(L.string("search.title"), systemImage: "magnifyingglass")
                        }
                        NavigationLink {
                            MusicBrowseView(viewModel: viewModel)
                        } label: {
                            Label(L.string("browse.title"), systemImage: "square.grid.2x2")
                        }
                        NavigationLink {
                            FavoritesView(viewModel: viewModel)
                        } label: {
                            Label(L.string("favorites.title"), systemImage: "heart")
                        }
                    }

                    recentHistorySection
                    collectedPlaylistsSection(containerWidth: geo.size.width)
                }
                .navigationTitle(L.string("plugin.title"))
                // The album/artist destinations live on the root
                // list: any pushed page (track list, search,
                // collection page) can set them through the shared
                // view model and the stack pushes the page.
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
    }

    /// "收藏歌单": a horizontal shelf of playlist cards (Yingxia
    /// shelf style), one card per saved playlist — the only
    /// playlist display; the vertical "我的歌单" list is gone.
    /// Card width is relative (~42% of the container, capped at
    /// 220 pt) and card height derives from it, so the shelf fits
    /// all six Duo morphologies. Tapping a card opens the same
    /// TrackListView the old list row opened; long-press offers
    /// Refresh (manual sync) and Delete.
    /// Recently played tracks (Phase 4): a horizontal row of
    /// cover cards, newest first. Tapping one plays it (resume
    /// picks up where it last stopped). Hidden while empty.
    @ViewBuilder
    private var recentHistorySection: some View {
        if !viewModel.recentHistory.isEmpty {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(viewModel.recentHistory, id: \.track.videoId) { entry in
                            Button {
                                viewModel.playHistoryEntry(entry)
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    if let cover = entry.track.coverURL {
                                        AsyncImage(url: cover) { image in
                                            image.resizable().scaledToFill()
                                        } placeholder: {
                                            Color.secondary.opacity(0.2)
                                        }
                                        .frame(width: 96, height: 96)
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                    } else {
                                        RoundedRectangle(cornerRadius: 10)
                                            .fill(Color.secondary.opacity(0.2))
                                            .frame(width: 96, height: 96)
                                            .overlay {
                                                Image(systemName: "music.note")
                                                    .foregroundStyle(.secondary)
                                            }
                                    }
                                    Text(entry.track.title)
                                        .font(.caption)
                                        .lineLimit(1)
                                        .frame(width: 96, alignment: .leading)
                                    if let artist = entry.track.artist {
                                        Text(artist)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .frame(width: 96, alignment: .leading)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                Text(L.string("history.title"))
            }
        }
    }

    private func collectedPlaylistsSection(containerWidth: CGFloat) -> some View {
        let cardWidth = min(containerWidth * 0.42, 220)
        // Cover (16:10) + title + count/badge + date rows.
        let cardHeight = cardWidth * 0.6 + 96
        return Section {
            if viewModel.playlists.isEmpty {
                Text(L.string("home.emptyPlaylists"))
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(viewModel.playlists) { playlist in
                            NavigationLink {
                                TrackListView(playlist: playlist, viewModel: viewModel)
                            } label: {
                                playlistCard(playlist, width: cardWidth, height: cardHeight)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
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
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            }
        } header: {
            Text(L.string("home.collectedPlaylists"))
        }
    }

    /// One shelf card: cover (the first track's cover, music.note
    /// placeholder when the list has none), title (2 lines), track
    /// count + source badge, last-sync date, and the refreshing
    /// spinner on the card being synced.
    private func playlistCard(_ playlist: SavedPlaylist, width: CGFloat, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let cover = playlist.tracks.first?.coverURL {
                AsyncImage(url: cover) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.secondary.opacity(0.2)
                }
                .frame(width: width, height: width * 0.6)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 10))
            } else {
                Image(systemName: "music.note")
                    .font(.title)
                    .foregroundStyle(.secondary)
                    .frame(width: width, height: width * 0.6)
                    .background(Color.secondary.opacity(0.2))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(playlist.title)
                    .font(.headline)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    Text(String(format: L.string("home.tracksCount"), playlist.tracks.count))
                    if let total = playlist.declaredTotalCount, total > playlist.tracks.count {
                        Text(String(format: L.string("home.declaredTotal"), total))
                    }
                    // Source badge: where the list comes from.
                    Text(sourceBadge(playlist))
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.15))
                        .clipShape(Capsule())
                    if viewModel.refreshingPlaylistId == playlist.playlistId {
                        ProgressView()
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                // Last sync (or the save date before any sync).
                Text(playlist.effectiveLastSync.formatted(date: .abbreviated, time: .omitted))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 2)
        }
        .frame(width: width, height: height, alignment: .top)
    }

    /// The shelf card's source badge: YouTube / Spotify by brand
    /// name, sourced lists by their platform's localised name.
    private func sourceBadge(_ playlist: SavedPlaylist) -> String {
        switch playlist.effectiveSource {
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

// MARK: - Track list

struct TrackListView: View {
    let playlist: SavedPlaylist
    @ObservedObject var viewModel: YTPlaylistViewModel
    /// The player is observed directly, like in the home view: the
    /// playing indicator (waveform / resolving spinner) must update
    /// when the player changes, not only when the list re-renders.
    @ObservedObject private var player: PlayerViewModel

    init(playlist: SavedPlaylist, viewModel: YTPlaylistViewModel) {
        self.playlist = playlist
        self.viewModel = viewModel
        _player = ObservedObject(wrappedValue: viewModel.player)
    }

    /// The list as saved right now: after a background sync the
    /// view model's copy is the fresh one, while the `playlist`
    /// this view was created with is the old snapshot.
    private var currentPlaylist: SavedPlaylist {
        viewModel.playlists.first(where: { $0.playlistId == playlist.playlistId }) ?? playlist
    }

    var body: some View {
        List {
            if !currentPlaylist.isComplete {
                Section {
                    Label(L.string("tracklist.incompleteNote"), systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if currentPlaylist.effectiveSource == .spotify {
                Section {
                    Label(L.string("tracklist.spotifyNote"), systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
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
                }
            }
            Section {
                ForEach(Array(currentPlaylist.tracks.enumerated()), id: \.element.id) { index, track in
                    trackRow(track, index: index)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            player.play(playlist: currentPlaylist, at: index)
                        }
                        .contextMenu {
                            Button {
                                Task { await viewModel.toggleLike(track: track) }
                            } label: {
                                Label(
                                    L.string(viewModel.isLikedSync(track: track) ? "favorites.unlike" : "favorites.like"),
                                    systemImage: viewModel.isLikedSync(track: track) ? "heart.slash" : "heart")
                            }
                            if let artist = track.artist, !artist.isEmpty {
                                Button {
                                    viewModel.artistDestination = artist
                                } label: {
                                    Label(L.string("artist.viewArtist"), systemImage: "person")
                                }
                            }
                            if MusicAlbumLookup.canLook(track) {
                                Button {
                                    Task { await viewModel.openAlbum(for: track) }
                                } label: {
                                    Label(L.string("collection.viewAlbum"), systemImage: "opticaldisc")
                                }
                            }
                        }
                }
            } header: {
                Text(String(format: L.string("tracklist.header"), currentPlaylist.tracks.count))
            }
        }
        .navigationTitle(currentPlaylist.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await viewModel.refresh(currentPlaylist) }
                } label: {
                    Label(L.string("home.refresh"), systemImage: "arrow.clockwise")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    player.play(playlist: currentPlaylist, at: 0)
                } label: {
                    Label(L.string("tracklist.playAll"), systemImage: "play.fill")
                }
            }
        }
        .onAppear {
            Task { await viewModel.autoSyncIfNeeded(playlist) }
        }
    }

    private func trackRow(_ track: PlaylistTrack, index: Int) -> some View {
        HStack(spacing: 12) {
            if let cover = track.coverURL {
                AsyncImage(url: cover) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.secondary.opacity(0.2)
                }
                .frame(width: 56, height: 42)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                Image(systemName: "music.note")
                    .frame(width: 56, height: 42)
                    .background(Color.secondary.opacity(0.2))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.subheadline)
                    .lineLimit(2)
                if let artist = track.artist {
                    Text(artist)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            if player.currentTrack?.videoId == track.videoId {
                if player.isResolving {
                    ProgressView()
                } else {
                    Image(systemName: "waveform")
                        .foregroundStyle(viewModel.context.theme.accentColor)
                }
            } else if let duration = track.durationSeconds {
                Text(formatDuration(duration))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}

// MARK: - Mini player
//
// Yingxia's MusicMiniPlayer pattern (design studied, code written
// fresh): a strip — square cover that crossfades on track change,
// title/artist, play/pause, next, stop. Tap opens Now Playing;
// a sideways swipe changes the song (left: next, right: previous),
// with the content following the finger and fading as it goes.
// A context menu offers Stop. The thin progress line stays.
// Root-level persistence is unchanged (1.0.3): the bar lives in
// YTPlaylistRootView's safeAreaInset, above the NavigationStack,
// so it survives every navigation push.
struct PlayerBar: View {
    @ObservedObject var player: PlayerViewModel
    /// How far the cover and title follow a sideways swipe, which
    /// changes the song.
    @State private var swipe: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                // Track info: tap to expand into Now Playing.
                HStack(spacing: 12) {
                    if let cover = player.currentTrack?.coverURL {
                        AsyncImage(url: cover) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Color.secondary.opacity(0.2)
                        }
                        .frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        // The next song's cover fades in over this
                        // one, as in Music, rather than cutting to it.
                        .id(cover)
                        .transition(.opacity)
                    } else {
                        Image(systemName: "music.note")
                            .frame(width: 44, height: 44)
                            .background(Color.secondary.opacity(0.2))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(player.currentTrack?.title ?? "")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if let errorKey = player.errorKey {
                            Button(L.string(errorKey)) { player.clearError() }
                                .font(.footnote)
                                .foregroundStyle(.orange)
                                .lineLimit(1)
                        } else {
                            Text(player.currentTrack?.artist ?? L.string("player.unknownArtist"))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { player.openNowPlaying() }
                // Swipe: the cover and title follow the finger and
                // fade; past the ends of the queue it only gives a
                // little (resistance), as in Yingxia.
                .offset(x: swipe)
                .opacity(1 - min(Double(abs(swipe)) / 120, 0.7))
                .frame(maxWidth: .infinity, alignment: .leading)
                .clipped()
                .animation(.easeInOut(duration: 0.35), value: player.currentTrack?.coverURL)

                Spacer()

                Group {
                    if player.isResolving {
                        ProgressView()
                            .frame(width: 36, height: 36)
                    } else {
                        Button {
                            player.togglePlayPause()
                        } label: {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .frame(width: 36, height: 36)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    Button {
                        player.nextTrack()
                    } label: {
                        Image(systemName: "forward.fill")
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    // Closes the strip without opening Now Playing
                    // first; playback stops.
                    Button {
                        player.stop()
                    } label: {
                        Image(systemName: "xmark")
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .font(.title3)
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 8)

            // Thin progress line.
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.25))
                        .frame(height: 3)
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: progressFraction * geo.size.width, height: 3)
                }
            }
            .frame(height: 3)
        }
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .shadow(radius: 4)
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
        .fullScreenCover(isPresented: $player.nowPlayingPresented) {
            NowPlayingView(player: player)
        }
        .fullScreenCover(isPresented: $player.videoPresented) {
            VideoPlayerView(player: player)
        }
    }

    private var progressFraction: Double {
        guard player.duration > 0 else { return 0 }
        return min(max(player.currentTime / player.duration, 0), 1)
    }
}
