import SwiftUI
import UIKit
import GnoixPluginKit

// MARK: - Home view
//
// Paste any public YouTube playlist link -> fetch its tracks -> save it
// into My Playlists -> play the tracks one after another with AVPlayer.
// No matching to other music sources anywhere: the tracks ARE the
// YouTube videos, and the audio is resolved from YouTube at play time.
// All user-visible strings go through `L.string(_:)` (plugin bundle,
// zh-Hans + en); no hardcoded Chinese-only UI.

@MainActor
final class YTPlaylistViewModel: ObservableObject {
    let context: GnoixModuleContext
    private let client = InnerTubeClient()
    private let spotifyClient = SpotifyClient()
    private let store: PlaylistStore
    let player: PlayerViewModel

    @Published var urlText = ""
    @Published var isAdding = false
    @Published var errorKey: String?
    @Published var playlists: [SavedPlaylist] = []
    @Published var refreshingPlaylistId: String?

    init(context: GnoixModuleContext) {
        self.context = context
        self.store = PlaylistStore(directory: context.storage.dataDirectory)
        self.player = PlayerViewModel { message in
            context.logger.log(message, level: .info, tag: "YTPlaylistPlugin")
        }
        Task { await reload() }
    }

    func reload() async {
        playlists = await store.loadAll()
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
            let playlist: SavedPlaylist
            switch parsed.source {
            case .youtube:
                playlist = try await client.fetchPlaylist(playlistId: parsed.id, sourceInput: input)
            case .spotify:
                playlist = try await spotifyClient.fetchPlaylist(playlistId: parsed.id, sourceInput: input)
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
    /// is older than the 30-minute throttle. Silent on failure.
    func autoSyncIfNeeded(_ playlist: SavedPlaylist) async {
        guard playlist.shouldAutoSync() else { return }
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
        guard context.network.isConnected else {
            if manual { errorKey = "playlist.error.network" }
            return
        }
        refreshingPlaylistId = playlist.playlistId
        defer { refreshingPlaylistId = nil }
        do {
            let fresh: SavedPlaylist
            switch playlist.effectiveSource {
            case .youtube:
                fresh = try await client.fetchPlaylist(playlistId: playlist.playlistId, sourceInput: playlist.sourceInput)
            case .spotify:
                fresh = try await spotifyClient.fetchPlaylist(playlistId: playlist.playlistId, sourceInput: playlist.sourceInput)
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

    func delete(at offsets: IndexSet) {
        for index in offsets {
            let playlist = playlists[index]
            Task {
                playlists = try await store.remove(playlistId: playlist.playlistId)
            }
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

    init(context: GnoixModuleContext) {
        self.context = context
        let vm = YTPlaylistViewModel(context: context)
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

                    Section(L.string("home.myPlaylists")) {
                        if viewModel.playlists.isEmpty {
                            Text(L.string("home.emptyPlaylists"))
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(viewModel.playlists) { playlist in
                                NavigationLink {
                                    TrackListView(playlist: playlist, viewModel: viewModel)
                                } label: {
                                    playlistRow(playlist)
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button {
                                        Task { await viewModel.refresh(playlist) }
                                    } label: {
                                        Label(L.string("home.refresh"), systemImage: "arrow.clockwise")
                                    }
                                    .tint(.blue)
                                }
                            }
                            .onDelete { viewModel.delete(at: $0) }
                        }
                    }
                }
                .navigationTitle(L.string("plugin.title"))
        }
    }

    private func playlistRow(_ playlist: SavedPlaylist) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(playlist.title)
                    .font(.headline)
                    .lineLimit(2)
                // Source badge: where the list comes from.
                Text(playlist.effectiveSource == .spotify ? "Spotify" : "YouTube")
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.15))
                    .clipShape(Capsule())
            }
            HStack(spacing: 8) {
                Text(String(format: L.string("home.tracksCount"), playlist.tracks.count))
                if let total = playlist.declaredTotalCount, total > playlist.tracks.count {
                    Text(String(format: L.string("home.declaredTotal"), total))
                }
                if !playlist.isComplete {
                    Label(L.string("home.incomplete"), systemImage: "exclamationmark.circle")
                }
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
        .padding(.vertical, 2)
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
            Section {
                ForEach(Array(currentPlaylist.tracks.enumerated()), id: \.element.id) { index, track in
                    trackRow(track, index: index)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            player.play(playlist: currentPlaylist, at: index)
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

// MARK: - Mini player (Apple Music style)
//
// Liquid Glass mini player: cover + title/artist + prev/play/next
// + a thin progress line. Tapping the track info expands to the
// full-screen Now Playing view; shuffle/repeat/stop live there.
struct PlayerBar: View {
    @ObservedObject var player: PlayerViewModel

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
                    } else {
                        Image(systemName: "music.note")
                            .frame(width: 44, height: 44)
                            .background(Color.secondary.opacity(0.2))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(player.currentTrack?.title ?? "")
                            .font(.subheadline)
                            .lineLimit(1)
                        if let errorKey = player.errorKey {
                            Button(L.string(errorKey)) { player.clearError() }
                                .font(.footnote)
                                .foregroundStyle(.red)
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

                Spacer()

                if player.isResolving {
                    ProgressView()
                }
                Button {
                    player.previousTrack()
                } label: {
                    Image(systemName: "backward.fill")
                }
                Button {
                    player.togglePlayPause()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                }
                .font(.title3)
                Button {
                    player.nextTrack()
                } label: {
                    Image(systemName: "forward.fill")
                }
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
        .fullScreenCover(isPresented: $player.nowPlayingPresented, onDismiss: {
            player.nowPlayingDismissed()
        }) {
            NowPlayingView(player: player)
        }
    }

    private var progressFraction: Double {
        guard player.duration > 0 else { return 0 }
        return min(max(player.currentTime / player.duration, 0), 1)
    }
}
