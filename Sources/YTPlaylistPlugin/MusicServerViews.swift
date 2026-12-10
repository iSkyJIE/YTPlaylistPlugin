import SwiftUI

// MARK: - One Subsonic server's page (Yingxia `MusicServerViews.swift`, 65b207d)
//
// Aloha adaptations:
// - Yingxia's `Store` environment and `MusicQueue(tracks:start:source:)`
//   do not exist here: rows play through `MusicOwnPlayButtons.play`
//   (windowed queue → synthetic `SavedPlaylist` → `PlayerViewModel`),
//   and pages take the shared `AlohaViewModel` as a parameter, the
//   way `MusicCollectionView` and `LikedSongsView` do.
// - Yingxia's `MusicCollectionRow` is Aloha's `MusicOwnCollectionRow`
//   (`MusicOwnViews.swift`, after `MusicSearchView.collectionRow`);
//   `EmptyResults` is Aloha's shared `emptyState(...)` helper
//   (`FavoritesView.swift`); the header tile is the 48pt tile of
//   `MusicOwnLinkLabel` at `MusicLayout.art * 1.2` — here 48 * 1.2,
//   the home tile being 48pt.
// - `L.string` keys are new for Wave 4 (see the Wave 3B report);
//   existing keys are reused wherever one already exists.

/// What a server's page lists. (Yingxia `MusicServerSection`,
/// `MusicServerViews.swift:5-14`, 65b207d.)
enum MusicServerSection: String, CaseIterable, Hashable {
    case recent, albums, artists, playlists, starred, random
    var name: String {
        switch self {
        case .recent: L.string("own.recentlyAdded")
        case .albums: L.string("search.kind.albums")
        case .artists: L.string("search.kind.artists")
        case .playlists: L.string("search.kind.playlists")
        case .starred: L.string("own.starred")
        case .random: L.string("own.random")
        }
    }
}

/// One server's page and its lists, fetched as they are first
/// shown. (Yingxia `MusicServerPageModel`,
/// `MusicServerViews.swift:20-101`, 65b207d.)
@MainActor @Observable final class MusicServerPageModel {
    let serverID: String
    var section: MusicServerSection = .recent { didSet { Task { await load(section) } } }
    private(set) var albums: [MusicServerSection: [MusicCollection]] = [:]
    private(set) var artists: [MusicServerArtist]?
    private(set) var playlists: [MusicCollection]?
    private(set) var starred: SubsonicClient.Results?
    private(set) var random: [PlaylistTrack]?
    private(set) var results: SubsonicClient.Results?
    private(set) var loading = false
    private(set) var error: String?
    /// Albums A–Z come a page at a time; false once a page came back short.
    private(set) var moreAlbums = true
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    static let page = 60

    init(serverID: String) { self.serverID = serverID }

    var client: SubsonicClient? { MusicServerLibrary.shared.client(serverID) }

    func load(_ section: MusicServerSection, again: Bool = false) async {
        guard let client else { error = L.string("own.serverRemoved"); return }
        switch section {
        case .recent, .albums: if albums[section] != nil && !again { return }
        case .artists: if artists != nil && !again { return }
        case .playlists: if playlists != nil && !again { return }
        case .starred: if starred != nil && !again { return }
        case .random: if random != nil && !again { return }
        }
        loading = true; error = nil
        defer { loading = false }
        do {
            switch section {
            case .recent: albums[.recent] = try await client.albums(.newest, size: Self.page)
            case .albums:
                let first = try await client.albums(.alphabeticalByName, size: Self.page)
                albums[.albums] = first; moreAlbums = first.count == Self.page
            case .artists: artists = try await client.artists()
            case .playlists: playlists = try await client.playlists()
            case .starred: starred = try await client.starred()
            case .random: random = try await client.randomSongs(50)
            }
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// The next page of albums A–Z, when the last row shows.
    func loadMoreAlbums() async {
        guard section == .albums, moreAlbums, !loading, let client, let shown = albums[.albums] else { return }
        loading = true
        defer { loading = false }
        if let next = try? await client.albums(.alphabeticalByName, size: Self.page, offset: shown.count) {
            albums[.albums] = shown + next.filter { item in !shown.contains { $0.id == item.id } }
            moreAlbums = next.count == Self.page
        } else {
            moreAlbums = false
        }
    }

    /// Searches after a pause in typing; empty text goes back to the lists.
    func search(_ text: String) {
        searchTask?.cancel()
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { results = nil; return }
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let client else { return }
            loading = true
            defer { loading = false }
            do {
                let found = try await client.search(query)
                if !Task.isCancelled { results = found; error = nil }
            } catch {
                if !Task.isCancelled { self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
            }
        }
    }
}

/// A server's page: recently added, albums, artists, playlists,
/// starred and random songs, and search, each played through the
/// queue like any list. (Yingxia `MusicServerView`,
/// `MusicServerViews.swift:102-259`, 65b207d.)
struct MusicServerView: View {
    let serverID: String
    let viewModel: AlohaViewModel
    @State private var model: MusicServerPageModel
    @State private var query = ""

    init(serverID: String, viewModel: AlohaViewModel) {
        self.serverID = serverID
        self.viewModel = viewModel
        _model = State(initialValue: MusicServerPageModel(serverID: serverID))
    }

    private var server: MusicServer? { MusicOwnModel.shared.servers.first { $0.id == serverID } }

    var body: some View {
        let title = server?.displayName ?? L.string("music.platform.server")
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                header(title).padding(.bottom, 16)
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    MusicOwnChips(sections: MusicServerSection.allCases, name: \.name, selection: $model.section)
                    content
                } else {
                    searchResults
                }
                if model.loading { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40) }
                if let error = model.error {
                    emptyState(symbol: "exclamationmark.triangle", title: L.string("collection.loadFailed"), message: error,
                               problem: true, actionTitle: L.string("collection.retry"),
                               actionPerform: { Task { await model.load(model.section, again: true) } },
                               settings: viewModel.settingsStore.settings)
                        .padding(.vertical, 24)
                }
            }
            .padding(16)
            .frame(maxWidth: 1240)
            .frame(maxWidth: .infinity)
        }
        .musicOwnSearch(text: $query, prompt: String(format: L.string("own.searchServer"), title))
        .onChange(of: query) { _, text in model.search(text) }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .alohaPlayerInset(player: viewModel.player)
        .task {
            await model.load(model.section)
            await MusicOwnModel.shared.syncStars(serverID)
        }
    }

    private func header(_ title: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "server.rack")
                .font(.system(size: 48 * 1.2 * 0.42, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 48 * 1.2, height: 48 * 1.2)
                .background(MusicOwnTint.server.gradient, in: RoundedRectangle(cornerRadius: 48 * 1.2 * 0.3, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                if let server {
                    Text([server.summary, server.username].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.section {
        case .recent, .albums:
            let albums = model.albums[model.section] ?? []
            if albums.isEmpty, !model.loading, model.error == nil, model.albums[model.section] != nil {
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
                .onAppear { if album.id == albums.last?.id { Task { await model.loadMoreAlbums() } } }
            }
        case .artists:
            ForEach(model.artists ?? []) { artist in
                MusicOwnArtistRow(name: artist.name,
                                  detail: artist.albumCount.map { String(format: L.string("own.albumsCount"), $0) } ?? "",
                                  artwork: artist.artwork) {
                    MusicServerArtistView(serverID: serverID, artistID: artist.id, name: artist.name, viewModel: viewModel)
                }
            }
        case .playlists:
            if model.playlists?.isEmpty == true {
                emptyState(symbol: "music.note.list", title: L.string("own.noPlaylists"), message: nil,
                           settings: viewModel.settingsStore.settings)
            }
            ForEach(model.playlists ?? []) { playlist in
                NavigationLink {
                    MusicCollectionView(collection: playlist, viewModel: viewModel)
                } label: {
                    MusicOwnCollectionRow(collection: playlist)
                }
                .buttonStyle(.plain)
            }
        case .starred:
            if let starred = model.starred {
                if starred.songs.isEmpty && starred.albums.isEmpty && starred.artists.isEmpty {
                    emptyState(symbol: "star", title: L.string("own.nothingStarred"), message: L.string("own.starredEmpty"),
                               settings: viewModel.settingsStore.settings)
                }
                results(starred, source: L.string("own.starred"))
            }
        case .random:
            if let random = model.random {
                HStack(spacing: 10) {
                    MusicOwnPlayButtons(tracks: random, source: MusicServerSection.random.name, player: viewModel.player)
                    Button { Task { await model.load(.random, again: true) } } label: {
                        ControlButtonLabel(title: L.string("own.newMix"), systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(GlassButtonStyle())
                }
                .fixedSize().padding(.bottom, 12)
                songs(random, source: MusicServerSection.random.name)
            }
        }
    }

    @ViewBuilder private var searchResults: some View {
        if let results = model.results {
            if results.songs.isEmpty && results.albums.isEmpty && results.artists.isEmpty && !model.loading {
                emptyState(symbol: "magnifyingglass", title: L.string("favorites.noMatchingSongs"), message: nil,
                           settings: viewModel.settingsStore.settings)
            }
            self.results(results, source: query)
        }
    }

    @ViewBuilder private func results(_ results: SubsonicClient.Results, source: String) -> some View {
        if !results.songs.isEmpty {
            Text(L.string("search.kind.songs")).font(.title2.bold()).padding(.bottom, 4)
            songs(results.songs, source: source)
        }
        if !results.albums.isEmpty {
            Text(L.string("search.kind.albums")).font(.title2.bold()).padding(.top, 16).padding(.bottom, 4)
            ForEach(results.albums) { album in
                NavigationLink {
                    MusicCollectionView(collection: album, viewModel: viewModel)
                } label: {
                    MusicOwnCollectionRow(collection: album)
                }
                .buttonStyle(.plain)
            }
        }
        if !results.artists.isEmpty {
            Text(L.string("search.kind.artists")).font(.title2.bold()).padding(.top, 16).padding(.bottom, 4)
            ForEach(results.artists) { artist in
                MusicOwnArtistRow(name: artist.name,
                                  detail: artist.albumCount.map { String(format: L.string("own.albumsCount"), $0) } ?? "",
                                  artwork: artist.artwork) {
                    MusicServerArtistView(serverID: serverID, artistID: artist.id, name: artist.name, viewModel: viewModel)
                }
            }
        }
    }

    private func songs(_ tracks: [PlaylistTrack], source: String) -> some View {
        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
            MusicTrackRow(track: track, viewModel: viewModel)
                .contentShape(Rectangle())
                .onTapGesture {
                    MusicOwnPlayButtons.play(tracks, start: index, source: source, player: viewModel.player)
                }
        }
    }
}

/// An artist on a server: their albums, and Play and Shuffle
/// across them. Go to Artist from a song knows only the name, and
/// finds the artist by a search first. (Yingxia
/// `MusicServerArtistView`, `MusicServerViews.swift:261-330`,
/// 65b207d.)
struct MusicServerArtistView: View {
    let serverID: String
    let artistID: String?
    let name: String
    let viewModel: AlohaViewModel
    @State private var albums: [MusicCollection]?
    @State private var tracks: [PlaylistTrack] = []
    @State private var error: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                VStack(alignment: .leading, spacing: 14) {
                    Text(L.string("own.artist")).font(.caption.weight(.semibold)).foregroundStyle(viewModel.player.themeAccent)
                    MusicOwnPlayButtons(tracks: tracks, source: name, player: viewModel.player)
                }
                .padding(.bottom, 20)
                if albums == nil && error == nil { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 60) }
                if let error {
                    emptyState(symbol: "exclamationmark.triangle", title: L.string("collection.loadFailed"), message: error,
                               problem: true, settings: viewModel.settingsStore.settings)
                } else if albums?.isEmpty == true {
                    emptyState(symbol: "square.stack", title: L.string("own.noAlbums"), message: nil,
                               settings: viewModel.settingsStore.settings)
                }
                ForEach(albums ?? []) { album in
                    NavigationLink {
                        MusicCollectionView(collection: album, viewModel: viewModel)
                    } label: {
                        MusicOwnCollectionRow(collection: album)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
            .frame(maxWidth: 1240)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .alohaPlayerInset(player: viewModel.player)
        .task { await load() }
    }

    private func load() async {
        guard albums == nil, let client = MusicServerLibrary.shared.client(serverID) else { return }
        do {
            var id = artistID
            if id == nil {
                let found = try await client.search(name, songs: 0, albums: 0, artists: 10).artists
                id = (found.first { $0.name.caseInsensitiveCompare(name) == .orderedSame } ?? found.first)?.id
            }
            guard let id else { albums = []; return }
            let list = try await client.artist(id).albums
            albums = list
            // The songs of the first albums, for Play and Shuffle:
            // enough for a queue without asking for every album.
            var songs: [PlaylistTrack] = []
            for album in list.prefix(12) {
                guard let albumID = MusicServerRef.decode(album.collectionID)?.id, let more = try? await client.album(albumID) else { continue }
                songs += more
                if songs.count >= MusicCollections.trackLimit { break }
            }
            tracks = songs
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
