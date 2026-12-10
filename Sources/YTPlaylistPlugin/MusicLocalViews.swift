import SwiftUI
import UniformTypeIdentifiers

// MARK: - Local folders' page (Yingxia `MusicLocalViews.swift`, 65b207d)
//
// Aloha adaptations:
// - Yingxia's `Store` environment and `MusicQueue` do not exist
//   here: rows play through `MusicOwnPlayButtons.play` (windowed
//   queue → synthetic `SavedPlaylist` → `PlayerViewModel`), and
//   pages take the shared `AlohaViewModel` as a parameter, the way
//   `MusicCollectionView` and `LikedSongsView` do.
// - Yingxia's `MusicCollectionRow` is Aloha's
//   `MusicOwnCollectionRow` (`MusicOwnViews.swift`);
//   `EmptyResults` is Aloha's shared `emptyState(...)` helper
//   (`FavoritesView.swift`); search is the shared
//   `PushedSearchField` via `musicOwnSearch`.
// - `emptyMessage`: Yingxia's iOS text promises a copy into
//   "Yingxia's folder in the Files app" — this plugin has no
//   Documents folder of its own (plan §7), so the Aloha text
//   only promises the picker (Files, iCloud Drive, USB). The gap
//   is stated in the Wave 3B report; no plugin folder is invented.
// - `L.string` keys are new for Wave 4 (see the Wave 3B report);
//   existing keys are reused wherever one already exists.

/// What the local library page lists. (Yingxia
/// `MusicLocalSection`, `MusicLocalViews.swift:5-14`, 65b207d.)
enum MusicLocalSection: String, CaseIterable, Hashable {
    case songs, albums, artists
    var name: String {
        switch self {
        case .songs: L.string("search.kind.songs")
        case .albums: L.string("search.kind.albums")
        case .artists: L.string("search.kind.artists")
        }
    }
}

/// The songs in the listener's folders: songs, albums and artists
/// from the index, searched there, and indexed again when the page
/// opens if the last run was a while ago, or at once from Rescan.
/// (Yingxia `MusicLocalView`, `MusicLocalViews.swift:18-157`,
/// 65b207d.)
struct MusicLocalView: View {
    let viewModel: AlohaViewModel
    static var title: String { L.string("music.platform.local") }
    @State private var section = MusicLocalSection.songs
    @State private var query = ""
    @State private var songs: [PlaylistTrack]?
    @State private var albums: [MusicCollection] = []
    @State private var artists: [MusicLocalArtist] = []
    @State private var picking = false
    @State private var failure: String?

    var body: some View {
        let own = MusicOwnModel.shared
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                header.padding(.bottom, 16)
                MusicOwnChips(sections: MusicLocalSection.allCases, name: \.name, selection: $section)
                if let songs {
                    content(songs)
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 60)
                }
            }
            .padding(16)
            .frame(maxWidth: 1240)
            .frame(maxWidth: .infinity)
        }
        .musicOwnSearch(text: $query, prompt: L.string("own.searchLocal"))
        .navigationTitle(Self.title)
        .navigationBarTitleDisplayMode(.inline)
        .alohaPlayerInset(player: viewModel.player)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { add(url) }
        }
        .alert(L.string("own.unableToAddFolder"), isPresented: Binding { failure != nil } set: { if !$0 { failure = nil } }) {
            Button(L.string("own.ok")) { failure = nil }
        } message: { Text(failure ?? "") }
        .task(id: "\(query)|\(section.rawValue)|\(own.localRevision)") { await load() }
        .task {
            await own.scanLocal()
        }
    }

    private var header: some View {
        let own = MusicOwnModel.shared
        return VStack(alignment: .leading, spacing: 14) {
            Group {
                if let scan = own.scan {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(scan.toRead > 0
                             ? String(format: L.string("own.reading"), scan.read, scan.toRead)
                             : String(format: L.string("own.indexing"), scan.found))
                    }
                } else {
                    Text([String(format: L.string("home.tracksCount"), own.localSongs),
                          own.folders.map(\.name).joined(separator: ", ")].filter { !$0.isEmpty }.joined(separator: " · "))
                        .lineLimit(2)
                }
            }
            .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            HStack(spacing: 10) {
                MusicOwnPlayButtons(tracks: songs ?? [], source: Self.title, player: viewModel.player)
                Button { Task { await own.scanLocal(force: true) } } label: {
                    ControlButtonLabel(title: L.string("own.rescan"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(GlassButtonStyle()).disabled(own.scan != nil)
                Button { picking = true } label: {
                    ControlButtonLabel(title: L.string("own.addFolderButton"), systemImage: "folder.badge.plus")
                }
                .buttonStyle(GlassButtonStyle())
            }
            .fixedSize()
        }
    }

    @ViewBuilder private func content(_ songs: [PlaylistTrack]) -> some View {
        switch section {
        case .songs:
            if songs.isEmpty {
                if query.isEmpty {
                    emptyState(symbol: "folder", title: L.string("own.noSongsYet"), message: Self.emptyMessage,
                               settings: viewModel.settingsStore.settings)
                } else {
                    emptyState(symbol: "magnifyingglass", title: L.string("favorites.noMatchingSongs"), message: nil,
                               settings: viewModel.settingsStore.settings)
                }
            }
            ForEach(Array(songs.enumerated()), id: \.element.id) { index, track in
                MusicTrackRow(track: track, viewModel: viewModel)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        MusicOwnPlayButtons.play(songs, start: index, source: Self.title, player: viewModel.player)
                    }
            }
        case .albums:
            if albums.isEmpty {
                emptyState(symbol: "square.stack", title: L.string("own.noAlbums"), message: nil,
                           settings: viewModel.settingsStore.settings)
            }
            ForEach(albums) { album in
                NavigationLink {
                    MusicCollectionView(collection: album, viewModel: viewModel)
                } label: {
                    MusicOwnCollectionRow(collection: album)
                }
                .buttonStyle(.plain)
            }
        case .artists:
            if artists.isEmpty {
                emptyState(symbol: "music.mic", title: L.string("own.noArtists"), message: nil,
                           settings: viewModel.settingsStore.settings)
            }
            ForEach(artists) { artist in
                MusicOwnArtistRow(name: artist.name.isEmpty ? L.string("own.unknownArtist") : artist.name,
                                  detail: String(format: L.string("home.tracksCount"), artist.songs)) {
                    MusicLocalArtistView(name: artist.name, viewModel: viewModel)
                }
            }
        }
    }

    /// Where the songs come from. (Yingxia
    /// `MusicLocalView.emptyMessage`, `MusicLocalViews.swift:127-134`,
    /// 65b207d — adapted: no "copy songs into Yingxia's folder"
    /// clause, because this plugin has no folder in Files; folders
    /// come only from the picker.)
    static var emptyMessage: String {
        L.string("own.localEmptyMessage")
    }

    /// The lists from the index, read away from the main thread.
    /// (Yingxia `MusicLocalViews.swift:136-150`, 65b207d — 250ms
    /// debounce for typed text, none for an empty query.)
    private func load() async {
        let text = query, section = section
        try? await Task.sleep(for: .milliseconds(text.isEmpty ? 0 : 250))
        guard !Task.isCancelled else { return }
        let library = MusicLocalLibrary.shared
        let read = await Task.detached(priority: .userInitiated) { () -> ([PlaylistTrack], [MusicCollection], [MusicLocalArtist]) in
            switch section {
            case .songs: (library.songs(matching: text), [], [])
            case .albums: (library.songs(matching: ""), library.albums(matching: text), [])
            case .artists: (library.songs(matching: ""), [], library.artists(matching: text))
            }
        }.value
        guard !Task.isCancelled else { return }
        songs = read.0; albums = read.1; artists = read.2
    }

    private func add(_ url: URL) {
        do { try MusicOwnModel.shared.addFolder(url) } catch { failure = error.localizedDescription }
    }
}

/// The songs of one artist in the listener's folders. (Yingxia
/// `MusicLocalArtistView`, `MusicLocalViews.swift:158-196`, 65b207d.)
struct MusicLocalArtistView: View {
    let name: String
    let viewModel: AlohaViewModel
    @State private var tracks: [PlaylistTrack]?

    var body: some View {
        let title = name.isEmpty ? L.string("own.unknownArtist") : name
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                VStack(alignment: .leading, spacing: 14) {
                    Text(L.string("own.artist")).font(.caption.weight(.semibold)).foregroundStyle(viewModel.player.themeAccent)
                    Text(String(format: L.string("home.tracksCount"), tracks?.count ?? 0)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    MusicOwnPlayButtons(tracks: tracks ?? [], source: title, player: viewModel.player)
                }
                .padding(.bottom, 20)
                let tracks = tracks ?? []
                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                    MusicTrackRow(track: track, viewModel: viewModel)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            MusicOwnPlayButtons.play(tracks, start: index, source: title, player: viewModel.player)
                        }
                }
            }
            .padding(16)
            .frame(maxWidth: 1240)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .alohaPlayerInset(player: viewModel.player)
        .task {
            let name = name
            tracks = await Task.detached { MusicLocalLibrary.shared.tracks(artist: name) }.value
        }
    }
}
