import SwiftUI

// MARK: - Artist page
//
// An artist's songs, albums and Apple Music albums. The songs come
// from the four song catalogs searched for the artist's name and
// filtered to tracks whose artist names the artist (Yingxia's
// artist search is a song search filtered by artist, not a
// dedicated artist endpoint); the albums come from the QQ and
// NetEase album searches filtered the same way, plus NetEase's
// artist record for the photo and counts, plus Apple Music's
// albums for the artist when Apple knows them.

struct MusicArtistView: View {
    let name: String
    /// A known artist record (from search or a collection), when
    /// the page was opened with one — its photo and counts show
    /// immediately; otherwise the page looks the artist up itself.
    let artist: MusicArtist?
    @ObservedObject var viewModel: YTPlaylistViewModel
    @State private var songs: [PlaylistTrack] = []
    @State private var albums: [MusicCollection] = []
    @State private var appleAlbums: [AppleMusicMetadata] = []
    @State private var record: MusicArtist?
    @State private var isLoading = false
    @State private var loaded = false

    init(name: String, artist: MusicArtist? = nil, viewModel: YTPlaylistViewModel) {
        self.name = name
        self.artist = artist
        self.viewModel = viewModel
        _record = State(initialValue: artist)
    }

    var body: some View {
        List {
            Section {
                HStack(alignment: .top, spacing: 16) {
                    if let cover = record?.artworkURL {
                        AsyncImage(url: cover) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Color.secondary.opacity(0.2)
                        }
                        .frame(width: 96, height: 96)
                        .clipShape(Circle())
                    } else {
                        Image(systemName: "person.circle.fill")
                            .font(.system(size: 96))
                            .foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(name)
                            .font(.title2.weight(.semibold))
                            .lineLimit(2)
                        if let record {
                            HStack(spacing: 6) {
                                if let albums = record.albumCount {
                                    Text(String(format: L.string("artist.albumsCount"), albums))
                                }
                                if let songs = record.songCount {
                                    Text(String(format: L.string("artist.songsCount"), songs))
                                }
                            }
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        }
                        if isLoading {
                            ProgressView(L.string("artist.loading"))
                                .font(.footnote)
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            if !songs.isEmpty {
                Section {
                    ForEach(Array(songs.enumerated()), id: \.element.id) { index, track in
                        artistRow(track)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                playSongs(from: index)
                            }
                            .contextMenu {
                                Button {
                                    Task { await viewModel.toggleLike(track: track) }
                                } label: {
                                    Label(
                                        L.string(viewModel.isLikedSync(track: track) ? "favorites.unlike" : "favorites.like"),
                                        systemImage: viewModel.isLikedSync(track: track) ? "heart.slash" : "heart")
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
                    Text(L.string("artist.topSongs"))
                }
            }

            if !albums.isEmpty {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(albums) { album in
                                NavigationLink {
                                    MusicCollectionView(collection: album, viewModel: viewModel)
                                } label: {
                                    CollectionCard(collection: album, width: 160)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 2)
                        .padding(.vertical, 2)
                    }
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                } header: {
                    Text(L.string("artist.albums"))
                }
            }

            if !appleAlbums.isEmpty {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(appleAlbums) { album in
                                NavigationLink {
                                    AppleMusicAlbumView(metadata: album, viewModel: viewModel)
                                } label: {
                                    AppleAlbumCard(metadata: album, width: 160)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 2)
                        .padding(.vertical, 2)
                    }
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                } header: {
                    Text(L.string("artist.appleAlbums"))
                }
            }

            if loaded, songs.isEmpty, albums.isEmpty, appleAlbums.isEmpty {
                Section {
                    Text(L.string("artist.empty"))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await load()
        }
    }

    // MARK: Load

    private func load() async {
        guard !loaded, !isLoading else { return }
        isLoading = true
        defer { isLoading = false; loaded = true }
        let query = name
        // Songs: four catalogs in parallel, filtered to tracks
        // whose artist names this artist.
        let catalogs: [any MusicCatalogSource] = [
            QQMusicCatalog(), NeteaseMusicCatalog(), MiguMusicCatalog(), KuwoMusicCatalog(),
        ]
        let perCatalog = await withTaskGroup(of: [PlaylistTrack].self) { group in
            for catalog in catalogs {
                group.addTask { (try? await catalog.search(query, page: 1)) ?? [] }
            }
            var collected: [[PlaylistTrack]] = []
            for await tracks in group { collected.append(tracks) }
            return collected
        }
        let wanted = SourcedSearch.normalize(query)
        songs = SourcedSearch.merge(perCatalog).filter { track in
            guard let artist = track.artist else { return false }
            let normalized = SourcedSearch.normalize(artist)
            return normalized.contains(wanted) || wanted.contains(normalized)
        }
        // Albums: QQ + NetEase album search, same filter on the
        // subtitle (the album's artist).
        let albumSources: [any MusicCollectionSource] = [QQMusicCatalog(), NeteaseMusicCatalog()]
        let perSource = await withTaskGroup(of: [MusicCollection].self) { group in
            for source in albumSources {
                group.addTask { (try? await source.searchCollections(query, kind: .album, page: 1)) ?? [] }
            }
            var collected: [[MusicCollection]] = []
            for await collections in group { collected.append(collections) }
            return collected
        }
        albums = MusicCollections.rank(perSource.flatMap { $0 }, query: query).filter { collection in
            guard let owner = collection.subtitle else { return false }
            let normalized = SourcedSearch.normalize(owner)
            return normalized.contains(wanted) || wanted.contains(normalized)
        }
        // The NetEase artist record (photo, album/song counts) and
        // Apple's albums for the artist.
        if record == nil {
            record = try? await NeteaseMusicCatalog().searchArtists(query, page: 1)
                .first { SourcedSearch.normalize($0.name) == wanted }
        }
        if let appleID = await appleArtistID() {
            appleAlbums = (try? await AppleMusicCatalog().artistAlbums(artistID: appleID)) ?? []
        }
    }

    /// Apple's artist ID for this name: from the record the page
    /// opened with, else the first Apple artist match.
    private func appleArtistID() async -> String? {
        if let artist, artist.platform == nil { return artist.artistID }
        let matches = try? await AppleMusicCatalog().searchArtists(name)
        return matches?.first { SourcedSearch.normalize($0.name) == SourcedSearch.normalize(name) }?.artistID
            ?? matches?.first?.artistID
    }

    // MARK: Play / rows

    private func playSongs(from index: Int) {
        guard !songs.isEmpty else { return }
        let playlist = SavedPlaylist(
            playlistId: "artist-\(name)",
            title: name,
            sourceInput: "",
            isComplete: true,
            tracks: songs,
            source: songs.first?.source
        )
        viewModel.player.play(playlist: playlist, at: index)
    }

    private func artistRow(_ track: PlaylistTrack) -> some View {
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
                HStack(spacing: 6) {
                    if let artist = track.artist {
                        Text(artist)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let source = track.source,
                       let platform = MusicPlatform(rawValue: source.rawValue) {
                        Text(L.platformName(platform))
                            .font(.caption2)
                            .fontWeight(.semibold)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.15))
                            .clipShape(Capsule())
                    }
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

// MARK: - Apple album card (metadata only)

/// A card for an Apple Music album: same shape as CollectionCard,
/// from Apple metadata instead of a catalog collection.
struct AppleAlbumCard: View {
    let metadata: AppleMusicMetadata
    let width: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let cover = metadata.artworkURL {
                AsyncImage(url: cover) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.secondary.opacity(0.2)
                }
                .frame(width: width, height: width)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 10))
            } else {
                Image(systemName: "opticaldisc")
                    .font(.title)
                    .foregroundStyle(.secondary)
                    .frame(width: width, height: width)
                    .background(Color.secondary.opacity(0.2))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(metadata.title)
                    .font(.headline)
                    .lineLimit(2)
                if let artist = metadata.artist {
                    Text(artist)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    if let year = metadata.year {
                        Text(year)
                    }
                    if let count = metadata.trackCount {
                        Text(String(format: L.string("home.tracksCount"), count))
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 2)
        }
        .frame(width: width, alignment: .top)
    }
}
