import SwiftUI

// MARK: - Artist page (1.0.9 spec §5)
//
// An artist's songs, albums and Apple Music albums. The songs come
// from the four song catalogs searched for the artist's name and
// filtered to tracks whose artist names the artist (Yingxia's
// artist search is a song search filtered by artist, not a
// dedicated artist endpoint); the albums come from the QQ and
// NetEase album searches filtered the same way, plus NetEase's
// artist record for the photo and counts, plus Apple Music's
// albums for the artist when Apple knows them.
//
// Header: purple "Artist" kind word, the photo, the name, counts,
// and Play / Shuffle buttons over the top songs. There is no
// biography text to show: neither the catalogs nor the Apple
// Music metadata carry one, so the summary is the photo + counts
// + top songs (see the handoff).

struct MusicArtistView: View {
    let name: String
    /// A known artist record (from search or a collection), when
    /// the page was opened with one — its photo and counts show
    /// immediately; otherwise the page looks the artist up itself.
    let artist: MusicArtist?
    @ObservedObject var viewModel: AlohaViewModel
    @State private var songs: [PlaylistTrack] = []
    @State private var albums: [MusicCollection] = []
    @State private var appleAlbums: [AppleMusicMetadata] = []
    @State private var record: MusicArtist?
    @State private var isLoading = false
    @State private var loaded = false

    init(name: String, artist: MusicArtist? = nil, viewModel: AlohaViewModel) {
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
                        // Yingxia collection header: the kind caption
                        // takes the theme accent (`Brand.accent`).
                        Text(L.string("artist.kind"))
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(viewModel.settingsStore.settings.themeAccent)
                        Text(name)
                            .font(.title2.bold())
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
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                HStack(spacing: 12) {
                    Button {
                        playSongs(from: 0)
                    } label: {
                        Label(L.string("collection.play"), systemImage: "play.fill")
                    }
                    // Yingxia `.controlButton(prominent:)`: the
                    // prominent Play button is tinted with the theme
                    // accent (`Brand.accent`).
                    .buttonStyle(GlassButtonStyle(prominent: true, tint: viewModel.settingsStore.settings.themeAccent))
                    .disabled(songs.isEmpty)
                    Button {
                        playShuffledSongs()
                    } label: {
                        Label(L.string("collection.shuffle"), systemImage: "shuffle")
                    }
                    .buttonStyle(GlassButtonStyle())
                    .disabled(songs.isEmpty)
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            // (1.0.40) Rows sit on the theme canvas: the
            // background/separator modifiers live ON each
            // row, never on the Section or the List — the
            // 1.0.39 round put them on the Section and CI
            // plugin-ios rejected them (Build #255). Yingxia's
            // artist page has no white boxes — it is a
            // ScrollView + LazyVStack on the canvas
            // (`MusicArtistView`, MusicView.swift:768), rows
            // with no separators.

            if !songs.isEmpty {
                Section {
                    ForEach(Array(songs.enumerated()), id: \.element.id) { index, track in
                        MusicTrackRow(track: track, viewModel: viewModel)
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
                                Button {
                                    viewModel.player.playNext(track: track)
                                } label: {
                                    Label(L.string("search.playNext"), systemImage: "text.line.first.and.arrowtriangle.forward")
                                }
                                Button {
                                    viewModel.player.enqueue(track: track)
                                } label: {
                                    Label(L.string("search.enqueue"), systemImage: "text.append")
                                }
                                Button {
                                    Task { await viewModel.player.download(track: track) }
                                } label: {
                                    Label(L.string("search.download"), systemImage: "arrow.down.to.line")
                                }
                            }
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } header: {
                    Text(L.string("artist.topSongs"))
                }
            }

            if !albums.isEmpty {
                Section {
                    ScrollStrip {
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(Array(albums.enumerated()), id: \.element.id) { _, album in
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
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } header: {
                    Text(L.string("artist.albums"))
                }
            }

            if !appleAlbums.isEmpty {
                Section {
                    ScrollStrip {
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(Array(appleAlbums.enumerated()), id: \.element.id) { _, album in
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
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } header: {
                    Text(L.string("artist.appleAlbums"))
                }
            }

            if loaded, songs.isEmpty, albums.isEmpty, appleAlbums.isEmpty {
                Section {
                    Text(L.string("artist.empty"))
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
        }
        // Same no-card treatment as the collection page
        // (1.0.12): Yingxia's artist page lays its header,
        // actions and tracks straight on the page background.
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        // The theme canvas (1.0.35, Yingxia `screenBackdrop`).
        // The frame is Yingxia's `screenBackdrop` itself, which
        // sizes the canvas to the whole page (1.0.37). (1.0.39)
        // The 1.0.37 round put `.listRowBackground(Color.clear)`
        // on the List itself; that never reaches the rows — the
        // modifier belongs on the row — so on device the header
        // and the tracks still rendered as white boxes with
        // hairline separators (Jack 2026-12-08 15:39 HST).
        // (1.0.40) The 1.0.39 fix put the modifiers on the
        // Section instead; CI plugin-ios rejected that (Build
        // #255), so they now sit on each row / ForEach.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ThemeBackdrop(settings: viewModel.settingsStore.settings) }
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

    // MARK: Play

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

    /// Shuffle play (1.0.42): the whole list is shuffled, first
    /// track random — Yingxia `MusicQueue.shuffled(tracks)`
    /// (`MusicQueue.swift:22-26`).
    private func playShuffledSongs() {
        guard !songs.isEmpty else { return }
        let playlist = SavedPlaylist(
            playlistId: "artist-\(name)",
            title: name,
            sourceInput: "",
            isComplete: true,
            tracks: songs,
            source: songs.first?.source
        )
        viewModel.player.playShuffled(playlist: playlist)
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
                .clipShape(RoundedRectangle(cornerRadius: 12))
                // The cover lifts off the canvas, as Yingxia's
                // shelf tile does (`MusicCollectionTile`,
                // App/MusicMacBrowse.swift: `.shadow(color:
                // .black.opacity(0.12), radius: 6, y: 3)`).
                .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
            } else {
                Image(systemName: "opticaldisc")
                    .font(.title)
                    .foregroundStyle(.secondary)
                    .frame(width: width, height: width)
                    .background(Color.secondary.opacity(0.2))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(metadata.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                if let artist = metadata.artist {
                    Text(artist)
                        .font(.caption)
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
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 2)
        }
        .frame(width: width, alignment: .top)
    }
}
