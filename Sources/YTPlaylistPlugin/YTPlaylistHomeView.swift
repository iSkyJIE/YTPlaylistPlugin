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
    func addPlaylist() async {
        let input = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else {
            errorKey = "playlist.error.invalidInput"
            return
        }
        guard let playlistId = PlaylistURLParser.playlistID(from: input) else {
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
            let playlist = try await client.fetchPlaylist(playlistId: playlistId, sourceInput: input)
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
    func refresh(_ playlist: SavedPlaylist) async {
        guard context.network.isConnected else {
            errorKey = "playlist.error.network"
            return
        }
        refreshingPlaylistId = playlist.playlistId
        defer { refreshingPlaylistId = nil }
        do {
            let fresh = try await client.fetchPlaylist(playlistId: playlist.playlistId, sourceInput: playlist.sourceInput)
            playlists = try await store.update(fresh)
        } catch let error as PlaylistError {
            errorKey = error.localizationKey
        } catch {
            errorKey = "playlist.error.network"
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

struct YTPlaylistHomeView: View {
    let context: GnoixModuleContext
    @StateObject private var viewModel: YTPlaylistViewModel
    @StateObject private var language = LanguageRefresh()

    init(context: GnoixModuleContext) {
        self.context = context
        _viewModel = StateObject(wrappedValue: YTPlaylistViewModel(context: context))
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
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

                if viewModel.player.currentTrack != nil {
                    PlayerBar(player: viewModel.player)
                }
            }
        }
        // Re-render when the host language changes (see Localization.swift).
        .id(language.tick)
    }

    private func playlistRow(_ playlist: SavedPlaylist) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(playlist.title)
                .font(.headline)
                .lineLimit(2)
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
            Text(playlist.savedDate.formatted(date: .abbreviated, time: .omitted))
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

    var body: some View {
        List {
            if !playlist.isComplete {
                Section {
                    Label(L.string("tracklist.incompleteNote"), systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                ForEach(Array(playlist.tracks.enumerated()), id: \.element.id) { index, track in
                    trackRow(track, index: index)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            viewModel.player.play(playlist: playlist, at: index)
                        }
                }
            } header: {
                Text(String(format: L.string("tracklist.header"), playlist.tracks.count))
            }
        }
        .navigationTitle(playlist.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await viewModel.refresh(playlist) }
                } label: {
                    Label(L.string("home.refresh"), systemImage: "arrow.clockwise")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    viewModel.player.play(playlist: playlist, at: 0)
                } label: {
                    Label(L.string("tracklist.playAll"), systemImage: "play.fill")
                }
            }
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
            if viewModel.player.currentTrack?.videoId == track.videoId {
                if viewModel.player.isResolving {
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

// MARK: - Player bar

struct PlayerBar: View {
    @ObservedObject var player: PlayerViewModel
    @State private var dragValue: Double?

    var body: some View {
        VStack(spacing: 6) {
            if let track = player.currentTrack {
                HStack(spacing: 12) {
                    if let cover = track.coverURL {
                        AsyncImage(url: cover) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Color.secondary.opacity(0.2)
                        }
                        .frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title)
                            .font(.subheadline)
                            .lineLimit(1)
                        Text(track.artist ?? L.string("player.unknownArtist"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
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
                HStack(spacing: 8) {
                    Text(formatTime(dragValue ?? player.currentTime))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Slider(
                        value: Binding(
                            get: { dragValue ?? player.currentTime },
                            set: { dragValue = $0 }
                        ),
                        in: 0...max(player.duration, 1),
                        onEditingChanged: { editing in
                            if !editing, let value = dragValue {
                                player.seek(to: value)
                                dragValue = nil
                            }
                        }
                    )
                    Text(formatTime(player.duration))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                HStack(spacing: 20) {
                    Button {
                        player.toggleShuffle()
                    } label: {
                        Image(systemName: "shuffle")
                            .foregroundStyle(player.queue?.isShuffling == true ? Color.accentColor : .secondary)
                    }
                    Button {
                        player.cycleRepeatMode()
                    } label: {
                        Image(systemName: repeatIcon)
                            .foregroundStyle(player.queue?.repeatMode == .off ? .secondary : Color.accentColor)
                    }
                    Spacer()
                    if player.isResolving {
                        ProgressView(L.string("player.resolving"))
                            .font(.footnote)
                    } else if let errorKey = player.errorKey {
                        Button(L.string(errorKey)) { player.clearError() }
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    Button {
                        player.stop()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .foregroundStyle(.secondary)
                }
                .font(.footnote)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .shadow(radius: 4)
    }

    private var repeatIcon: String {
        switch player.queue?.repeatMode {
        case .one: return "repeat.1"
        case .all: return "repeat"
        default: return "repeat"
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let minutes = total / 60
        let secs = total % 60
        let hours = total / 3600
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes % 60, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}
