import SwiftUI

// MARK: - Artist page (1.0.9 spec §5)
//
// An artist's songs, albums and Apple Music albums. The songs come
// from the four song catalogs searched for the artist's name and
// filtered to tracks whose artist names the artist (Yingxia's
// artist search is a song search filtered by artist, not a
// dedicated artist endpoint); the albums come from the QQ and
// NetEase album searches filtered the same way, plus NetEase's
// artist record as a photo fallback, plus Apple Music's
// albums for the artist when Apple knows them.
//
// Header (Yingxia `MusicArtistView.header`,
// MusicView.swift:824-845): the purple "Artist" kind word, the
// Apple summary, then Play / Shuffle in a row spaced 10. iOS
// shows no name in the header — the navigation title carries it.
// The Apple summary (Yingxia `MusicAppleArtistSummary`,
// MusicAppleViews.swift:42-64) is a 96pt circle picture, genres
// and notes; the iTunes lookup returns no genres or notes, so
// the summary here is the picture alone. The Albums and Apple
// Music Albums strips below the songs have no Yingxia source —
// Yingxia's artist page is the summary, the buttons and the song
// rows — they are kept as content, with shelf metrics
// (`MusicBrowseMetrics`, MusicMacBrowse.swift:71).

struct MusicArtistView: View {
    let name: String
    /// A known artist record (from search or a collection), when
    /// the page was opened with one — its photo shows
    /// immediately; otherwise the page looks the artist up itself.
    let artist: MusicArtist?
    @ObservedObject var viewModel: AlohaViewModel
    @State private var songs: [PlaylistTrack] = []
    @State private var albums: [MusicCollection] = []
    @State private var appleAlbums: [AppleMusicMetadata] = []
    @State private var record: MusicArtist?
    @State private var appleRecord: MusicArtist?
    @State private var isLoading = false
    @State private var loaded = false
    @State private var loadFailed = false

    init(name: String, artist: MusicArtist? = nil, viewModel: AlohaViewModel) {
        self.name = name
        self.artist = artist
        self.viewModel = viewModel
        _record = State(initialValue: artist)
    }

    /// The header picture (Yingxia `MusicAppleArtistSummary`,
    /// `MusicAppleViews.swift:42-64`): Apple's picture when Apple
    /// knows the artist, else the NetEase record's. Yingxia
    /// shows no picture at all when Apple lacks the artist; the
    /// NetEase fallback is kept so the header is not bare.
    private var photoURL: URL? {
        appleRecord?.artworkURL ?? record?.artworkURL
    }

    var body: some View {
        List {
            Section {
                // Yingxia `MusicArtistView.header`
                // (`MusicView.swift:824-845`): kind caption, the
                // summary, then Play / Shuffle in a row spaced
                // 10, with 20 below the header.
                // (1.0.48) Checked against Yingxia
                // (`MusicView.swift:981-1009`): on iOS the header
                // has no title/details text of its own — the name
                // is the navigation title, and the summary is
                // `MusicAppleArtistSummary` (96pt circle photo +
                // genres + notes + Apple credit). The photo is
                // here; genres/notes/credit are NOT — the iTunes
                // lookup returns no genres or notes, so there is
                // nothing to show (gap, not invented). The Select
                // button of Yingxia's row is absent: this page has
                // no picker (gap). The Like button arrived in
                // 1.0.107 with liked-artist storage (Yingxia
                // #5389). NO
                // `.fixedSize()` on the button row: Yingxia has
                // it (`:1007`), but this page is a List and
                // `.fixedSize()` in a List row breaks Glass
                // button measurement (1.0.44). Since 1.0.130 the
                // label text itself is fixed-width
                // (`ControlButtonLabel`), so Play / Shuffle never
                // truncate in a narrow morphology either.
                VStack(alignment: .leading, spacing: 14) {
                    Text(L.string("artist.kind"))
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(viewModel.settingsStore.settings.themeAccent)
                    if let cover = photoURL {
                        AsyncImage(url: cover) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Color.secondary.opacity(0.2)
                        }
                        .frame(width: 96, height: 96)
                        .clipShape(Circle())
                    }
                    HStack(spacing: 10) {
                        // Yingxia disables Play / Shuffle only while
                        // the list is empty; Like stays live
                        // (`App/MusicView.swift:1008-1019`).
                        Group {
                            Button {
                                playSongs(from: 0)
                            } label: {
                                ControlButtonLabel(title: L.string("collection.play"), systemImage: "play.fill")
                            }
                            .buttonStyle(GlassButtonStyle(prominent: true, tint: viewModel.settingsStore.settings.themeAccent))
                            Button {
                                playShuffledSongs()
                            } label: {
                                ControlButtonLabel(title: L.string("collection.shuffle"), systemImage: "shuffle")
                            }
                            .buttonStyle(GlassButtonStyle())
                        }
                        .disabled(songs.isEmpty)
                        // Liked Artists keeps them (1.0.107, Yingxia
                        // #5389: `MusicArtistLikeButton` with
                        // `.controlButton()`, `App/MusicView.swift:1018`;
                        // the picture kept is the header's — Apple's
                        // when Apple knows the artist, else the
                        // NetEase record's, as `photoURL` resolves).
                        MusicArtistLikeButton(viewModel: viewModel, name: name, artwork: photoURL)
                            .buttonStyle(GlassButtonStyle())
                    }
                }
                .padding(.bottom, 20)
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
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

            // Yingxia `MusicArtistView` (`MusicView.swift:785-793`):
            // while the search runs and nothing is in yet, a bare
            // spinner, full width, 60 above and below; when it
            // fails, an error state with retry; when it ends
            // empty, "No Matching Songs" under the `music.mic`
            // symbol. The retry re-runs the whole load.
            if isLoading, songs.isEmpty, albums.isEmpty, appleAlbums.isEmpty {
                Section {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 60)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            } else if loadFailed, songs.isEmpty, albums.isEmpty, appleAlbums.isEmpty {
                Section {
                    Label(L.string("collection.loadFailed"), systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    Button(L.string("collection.retry")) {
                        loadFailed = false
                        loaded = false
                        Task { await load() }
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }

            if !songs.isEmpty {
                Section {
                    ForEach(Array(songs.enumerated()), id: \.element.id) { index, track in
                        MusicTrackRow(track: track, viewModel: viewModel)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                playSongs(from: index)
                            }
                            .contextMenu {
                                // Yingxia `MusicTrackRow`'s menu
                                // (`MusicView.swift:526-545`): Like,
                                // Play Next, Add to Up Next, Add to
                                // Playlist, Go to Album, Play MV,
                                // then Download. (No Go to Artist
                                // here: this page already is the
                                // artist.)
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
                                    Label(L.string("search.enqueue"), systemImage: "text.append")
                                }
                                Button {
                                    viewModel.addToPlaylistTrack = track
                                } label: {
                                    Label(L.string("search.addToPlaylist"), systemImage: "plus")
                                }
                                if MusicAlbumLookup.canLook(track) {
                                    Button {
                                        Task { await viewModel.openAlbum(for: track) }
                                    } label: {
                                        Label(L.string("collection.viewAlbum"), systemImage: "opticaldisc")
                                    }
                                }
                                Button {
                                    playMusicVideo(for: track, at: index)
                                } label: {
                                    Label(L.string("search.playMV"), systemImage: "play.rectangle")
                                }
                                Divider()
                                Button {
                                    Task { await viewModel.player.download(track: track) }
                                } label: {
                                    Label(L.string("search.download"), systemImage: "arrow.down.to.line")
                                }
                            }
                    }
                    // (1.0.47) No "Top Songs" section header here:
                    // Yingxia's `MusicArtistView` (`MusicView.swift:914-933`)
                    // goes from `header(tracks).padding(.bottom, 20)`
                    // straight to the track rows — the header was an
                    // invented label that added its own height and
                    // spacing between the header and the first row.
                    // Yingxia's row rhythm (`MusicView.swift:387,521`):
                    // 2pt between rows, 6pt above and below an
                    // unnumbered row, so cover to cover is
                    // 6 + 2 + 6 = 14pt. A List stacks its rows at 0,
                    // so each row takes 1pt of inset top and bottom
                    // (6 + 1 + 1 + 6 = 14pt). Leading/trailing 16 is
                    // `Layout.gutter`.
                    .listRowInsets(EdgeInsets(top: 1, leading: 16, bottom: 1, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }

            if !albums.isEmpty {
                Section {
                    ScrollStrip {
                        // Yingxia shelf metrics
                        // (`MusicBrowseMetrics`, iOS:
                        // `MusicMacBrowse.swift:71`): 148pt covers,
                        // 14pt between tiles.
                        HStack(alignment: .top, spacing: 14) {
                            ForEach(Array(albums.enumerated()), id: \.element.id) { _, album in
                                NavigationLink {
                                    MusicCollectionView(collection: album, viewModel: viewModel)
                                } label: {
                                    CollectionCard(collection: album, width: 148)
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
                        HStack(alignment: .top, spacing: 14) {
                            ForEach(Array(appleAlbums.enumerated()), id: \.element.id) { _, album in
                                NavigationLink {
                                    AppleMusicAlbumView(metadata: album, viewModel: viewModel)
                                } label: {
                                    AppleAlbumCard(metadata: album, width: 148)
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

            if loaded, !loadFailed, songs.isEmpty, albums.isEmpty, appleAlbums.isEmpty {
                Section {
                    // Yingxia `MusicArtistView` (`MusicView.swift:947`):
                    // an `EmptyResults` — the `music.mic` symbol,
                    // "No Matching Songs", no message — on the
                    // theme canvas.
                    emptyState(symbol: "music.mic", title: L.string("artist.empty"), message: nil,
                               settings: viewModel.settingsStore.settings)
                }
            }
        }
        // Same no-card treatment as the collection page
        // (1.0.12): Yingxia's artist page lays its header,
        // actions and tracks straight on the page background.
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
        // (1.0.54) Yingxia `musicPlayerInset`: this page carries its own strip inset.
        .alohaPlayerInset(player: viewModel.player, contentGap: 16)
        .task {
            await load()
        }
    }

    // MARK: Load

    private func load() async {
        guard !loaded, !isLoading else { return }
        isLoading = true
        loadFailed = false
        defer { isLoading = false; loaded = true }
        let query = name
        // Songs: four catalogs in parallel, filtered to tracks
        // whose artist names this artist. When every catalog
        // throws, the search failed (Yingxia `search.failed`,
        // `MusicView.swift:788`) — an empty result from a
        // catalog that answered is not a failure.
        let catalogs: [any MusicCatalogSource] = [
            QQMusicCatalog(), NeteaseMusicCatalog(), MiguMusicCatalog(), KuwoMusicCatalog(),
        ]
        let perCatalog = await withTaskGroup(of: [PlaylistTrack]?.self) { group in
            for catalog in catalogs {
                group.addTask { try? await catalog.search(query, page: 1) }
            }
            var collected: [[PlaylistTrack]?] = []
            for await result in group { collected.append(result) }
            return collected
        }
        loadFailed = perCatalog.allSatisfy { $0 == nil }
        let wanted = SourcedSearch.normalize(query)
        songs = SourcedSearch.merge(perCatalog.compactMap { $0 }).filter { track in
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
        // The NetEase artist record (photo fallback when Apple
        // lacks the artist) and Apple's albums for the artist.
        if record == nil {
            record = try? await NeteaseMusicCatalog().searchArtists(query, page: 1)
                .first { SourcedSearch.normalize($0.name) == wanted }
        }
        if let appleArtist = await appleArtist() {
            appleRecord = appleArtist
            appleAlbums = (try? await AppleMusicCatalog().artistAlbums(artistID: appleArtist.artistID)) ?? []
        }
        // A liked artist keeps the picture found here for Liked
        // Artists (1.0.107, Yingxia `App/MusicView.swift:993-994`).
        if let photoURL {
            await viewModel.setArtistArtwork(photoURL, forArtist: name)
        }
    }

    /// Apple's artist record for this name: from the record the
    /// page opened with, else the first Apple artist match. The
    /// record carries the header picture (Yingxia's summary
    /// picture is Apple's).
    private func appleArtist() async -> MusicArtist? {
        if let artist, artist.platform == nil { return artist }
        let matches = try? await AppleMusicCatalog().searchArtists(name)
        return matches?.first { SourcedSearch.normalize($0.name) == SourcedSearch.normalize(name) }
            ?? matches?.first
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

    /// Play a row's MV (same pattern as the search page):
    /// the player only plays the MV of the current track, so a
    /// non-playing row starts playing first and its MV opens
    /// once the track is current.
    private func playMusicVideo(for track: PlaylistTrack, at index: Int) {
        if viewModel.player.currentTrack?.videoId == track.videoId {
            viewModel.player.openMusicVideo()
            return
        }
        playSongs(from: index)
        Task {
            try? await Task.sleep(for: .milliseconds(800))
            if viewModel.player.currentTrack?.videoId == track.videoId {
                viewModel.player.openMusicVideo()
            }
        }
    }
}

// MARK: - Apple album card (metadata only)

/// A card for an Apple Music album: same shape as CollectionCard,
/// from Apple metadata instead of a catalog collection.
struct AppleAlbumCard: View {
    let metadata: AppleMusicMetadata
    let width: CGFloat

    var body: some View {
        // Yingxia `MusicCollectionTile` (`MusicMacBrowse.swift:98-140`, iOS):
        // cover, then title `.subheadline.weight(.medium)` and
        // subtitle `.caption` secondary, in a VStack spaced 7
        // with the captions spaced 2. The cover's corner radius
        // is `MusicArtwork`'s default (`MusicMiniPlayer.swift:36`):
        // max(4, width * 0.12). (Yingxia's tile subtitle is the
        // album's subtitle or the platform name; this card's
        // subtitle is the artist, as an Apple album's artist is
        // the useful second line.)
        VStack(alignment: .leading, spacing: 7) {
            if let cover = metadata.artworkURL {
                AsyncImage(url: cover) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.secondary.opacity(0.2)
                }
                .frame(width: width, height: width)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: width * 0.12, style: .continuous))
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
                    .clipShape(RoundedRectangle(cornerRadius: width * 0.12, style: .continuous))
                    .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(metadata.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                if let artist = metadata.artist {
                    Text(artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(width: width, alignment: .top)
    }
}
