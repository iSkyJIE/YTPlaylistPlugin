import SwiftUI

// MARK: - Collection page (album / playlist / chart)
//
// The tracks of one collection, fetched when the page opens from
// the collection's own catalog (QQ or NetEase). Play All plays
// them as an ephemeral playlist; Save stores them into the 收藏歌单
// shelf (they never auto-sync — there is no upstream list to
// re-fetch); the heart likes the collection into Favorites.
// Albums are enriched with Apple Music metadata when the collection
// itself lacks a year or genre (best-effort, no failure shown).

struct MusicCollectionView: View {
    let collection: MusicCollection
    @ObservedObject var viewModel: YTPlaylistViewModel
    @State private var tracks: [PlaylistTrack] = []
    @State private var isLoading = false
    @State private var loadFailed = false
    @State private var apple: AppleMusicMetadata?
    @State private var saveMessageKey: String?

    var body: some View {
        List {
            Section {
                HStack(alignment: .top, spacing: 16) {
                    if let cover = collection.artworkURL {
                        AsyncImage(url: cover) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Color.secondary.opacity(0.2)
                        }
                        .frame(width: 120, height: 120)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    } else {
                        Image(systemName: collection.kind == .album ? "opticaldisc" : "music.note.list")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                            .frame(width: 120, height: 120)
                            .background(Color.secondary.opacity(0.2))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(collection.title)
                            .font(.title3.weight(.semibold))
                            .lineLimit(3)
                        if let subtitle = collection.subtitle {
                            Button {
                                // An album's subtitle is its artist.
                                if collection.kind == .album {
                                    viewModel.artistDestination = subtitle
                                }
                            } label: {
                                Text(subtitle)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            .buttonStyle(.plain)
                            .disabled(collection.kind != .album)
                        }
                        HStack(spacing: 6) {
                            Text(L.string(collection.kind == .album ? "collection.album" : "collection.playlist"))
                            Text(L.platformName(collection.platform))
                            if let year = collection.year ?? apple?.year {
                                Text(year)
                            }
                            if let genre = apple?.genre {
                                Text(genre)
                            }
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        if let count = collection.trackCount ?? (tracks.isEmpty ? nil : tracks.count) {
                            Text(String(format: L.string("home.tracksCount"), count))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 4)
                HStack(spacing: 12) {
                    Button {
                        playAll()
                    } label: {
                        Label(L.string("tracklist.playAll"), systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(tracks.isEmpty)
                    Button {
                        Task { await saveToShelf() }
                    } label: {
                        Label(L.string("search.savePlaylist"), systemImage: "plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    Button {
                        Task { await viewModel.toggleLike(collection: collection) }
                    } label: {
                        Label(
                            L.string(viewModel.isLikedSync(collection: collection) ? "favorites.unlike" : "favorites.like"),
                            systemImage: viewModel.isLikedSync(collection: collection) ? "heart.fill" : "heart")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                if let saveMessageKey {
                    Text(L.string(saveMessageKey))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if isLoading, tracks.isEmpty {
                Section {
                    ProgressView(L.string("collection.loading"))
                }
            } else if loadFailed, tracks.isEmpty {
                Section {
                    Label(L.string("collection.loadFailed"), systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else if !tracks.isEmpty {
                Section {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        collectionRow(track)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                playTracks(from: index)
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
                    Text(String(format: L.string("tracklist.header"), tracks.count))
                }
            }
        }
        .navigationTitle(collection.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await loadTracks()
            await loadAppleEnrichment()
        }
    }

    // MARK: Load

    /// The collection's own catalog (QQ or NetEase). A chart is a
    /// QQ playlist whose tracks come from the chart endpoint (see
    /// QQMusicCatalog.tracks(of:)).
    private var source: (any MusicCollectionSource)? {
        switch collection.platform {
        case .qq: return QQMusicCatalog()
        case .netease: return NeteaseMusicCatalog()
        case .kuwo, .migu, .ext: return nil
        }
    }

    private func loadTracks() async {
        guard let source else { return }
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            tracks = try await source.tracks(of: collection)
            loadFailed = false
        } catch {
            loadFailed = true
        }
    }

    /// Apple Music metadata for an album that lacks a year or
    /// genre: the first album match for "title artist". Best
    /// effort — a miss simply leaves the header as it is.
    private func loadAppleEnrichment() async {
        guard collection.kind == .album,
              collection.year == nil else { return }
        let query = ([collection.title] + [collection.subtitle].compactMap { $0 }).joined(separator: " ")
        guard !query.isEmpty else { return }
        if let match = try? await AppleMusicCatalog().searchAlbums(query).first {
            apple = match
        }
    }

    // MARK: Play / save

    private func playAll() {
        playTracks(from: 0)
    }

    private func playTracks(from index: Int) {
        guard !tracks.isEmpty else { return }
        let playlist = SavedPlaylist(
            playlistId: "collection-\(collection.id)",
            title: collection.title,
            sourceInput: "",
            isComplete: true,
            tracks: tracks,
            source: tracks.first?.source
        )
        viewModel.player.play(playlist: playlist, at: index)
    }

    private func saveToShelf() async {
        if await viewModel.saveSourcedPlaylist(title: collection.title, tracks: tracks) {
            saveMessageKey = "search.saved"
        } else {
            saveMessageKey = "search.saveFailed"
        }
    }

    // MARK: Rows

    private func collectionRow(_ track: PlaylistTrack) -> some View {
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
            if let duration = track.durationSeconds {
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
