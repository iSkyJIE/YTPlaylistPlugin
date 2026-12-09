import SwiftUI

// MARK: - Collection page (album / playlist / chart, 1.0.9 spec §5)
//
// The tracks of one collection, fetched when the page opens from
// the collection's own catalog (QQ or NetEase). Header: 150pt
// cover, purple kind word ("Album" / "Playlist"), title
// .title2.bold (at most 2 lines), a details line (subtitle ·
// track count · year · platform), then Play / Shuffle / Download /
// Like (icon only). Tracks are numbered song rows; when Apple
// Music has data for the album, an intro section follows.
// Play All plays them as an ephemeral playlist; Save stores them
// into the 收藏歌单 shelf (they never auto-sync — there is no
// upstream list to re-fetch); the heart likes the collection into
// Favorites. Albums are enriched with Apple Music metadata when
// the collection itself lacks a year or genre (best-effort, no
// failure shown).

struct MusicCollectionView: View {
    let collection: MusicCollection
    @ObservedObject var viewModel: AlohaViewModel
    @State private var tracks: [PlaylistTrack] = []
    @State private var isLoading = false
    @State private var loadFailed = false
    @State private var apple: AppleMusicMetadata?
    @State private var saveMessageKey: String?
    @State private var isDownloading = false

    /// The details line: subtitle · N songs · year · platform.
    private var detailsText: String {
        var parts: [String] = []
        if let subtitle = collection.subtitle, !subtitle.isEmpty {
            parts.append(subtitle)
        }
        if let count = collection.trackCount ?? (tracks.isEmpty ? nil : tracks.count) {
            parts.append(String(format: L.string("home.tracksCount"), count))
        }
        if let year = collection.year ?? apple?.year {
            parts.append(year)
        }
        parts.append(L.platformName(collection.platform))
        return parts.joined(separator: " · ")
    }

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
                        .frame(width: 150, height: 150)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    } else {
                        Image(systemName: collection.kind == .album ? "opticaldisc" : "music.note.list")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                            .frame(width: 150, height: 150)
                            .background(Color.secondary.opacity(0.2))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        // Yingxia collection header: the kind caption
                        // takes the theme accent (`Brand.accent`).
                        Text(L.string(collection.kind == .album ? "collection.album" : "collection.playlist"))
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(viewModel.settingsStore.settings.themeAccent)
                        Text(collection.title)
                            .font(.title2.bold())
                            .lineLimit(2)
                        Text(detailsText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .padding(.vertical, 4)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                HStack(spacing: 12) {
                    Button {
                        playAll()
                    } label: {
                        Label(L.string("collection.play"), systemImage: "play.fill")
                    }
                    // Yingxia `.controlButton(prominent:)`: the
                    // prominent Play button is tinted with the theme
                    // accent (`Brand.accent`).
                    .buttonStyle(GlassButtonStyle(prominent: true, tint: viewModel.settingsStore.settings.themeAccent))
                    .disabled(tracks.isEmpty)
                    Button {
                        playShuffled()
                    } label: {
                        Label(L.string("collection.shuffle"), systemImage: "shuffle")
                    }
                    .buttonStyle(GlassButtonStyle())
                    .disabled(tracks.isEmpty)
                    Button {
                        downloadAll()
                    } label: {
                        Image(systemName: "arrow.down.to.line")
                            .glassCircleButton()
                    }
                    .buttonStyle(.plain)
                    .disabled(tracks.isEmpty || isDownloading)
                    Button {
                        Task { await viewModel.toggleLike(collection: collection) }
                    } label: {
                        Image(systemName: viewModel.isLikedSync(collection: collection) ? "heart.fill" : "heart")
                            .glassCircleButton()
                            .foregroundStyle(viewModel.isLikedSync(collection: collection) ? .red : .primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L.string(viewModel.isLikedSync(collection: collection) ? "favorites.unlike" : "favorites.like"))
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                Button {
                    Task { await saveToShelf() }
                } label: {
                    Label(L.string("search.savePlaylist"), systemImage: "plus")
                        .font(.footnote)
                }
                .disabled(tracks.isEmpty)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                if let saveMessageKey {
                    Text(L.string(saveMessageKey))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            // (1.0.40) Rows sit on the theme canvas: the
            // background/separator modifiers live ON each
            // row, never on the Section or the List — the
            // 1.0.39 round put them on the Section and CI
            // plugin-ios rejected them (Build #255). Yingxia's
            // collection page has no white boxes — it is a
            // ScrollView + LazyVStack on the canvas
            // (`MusicCollectionView`, MusicView.swift:854),
            // rows with no separators.

            if isLoading, tracks.isEmpty {
                Section {
                    ProgressView(L.string("collection.loading"))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            } else if loadFailed, tracks.isEmpty {
                Section {
                    Label(L.string("collection.loadFailed"), systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    // Yingxia shows an `ErrorState` with retry
                    // (`MusicView.swift:878-884`): a failed load
                    // is retried from here, not by leaving the page.
                    Button(L.string("collection.retry")) {
                        Task { await loadTracks() }
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            } else if !tracks.isEmpty {
                Section {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        MusicTrackRow(track: track, viewModel: viewModel, index: index)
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
                    Text(String(format: L.string("tracklist.header"), tracks.count))
                }
            }

            if let apple {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        if let genre = apple.genre {
                            Text(genre)
                                .font(.subheadline)
                        }
                        if let year = apple.year {
                            Text(year)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Text(L.string("apple.metadataOnlyNote"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } header: {
                    Text(L.string("collection.about"))
                }
            }
        }
        // No section cards (1.0.12): Yingxia's collection page
        // lays the header, actions and tracks straight on the
        // page background — the default inset-grouped List drew
        // the header as a white rounded card.
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        // The theme canvas (1.0.35, Yingxia `screenBackdrop`):
        // this used to paint the system grouped background,
        // which hid the theme on this page. The frame is
        // Yingxia's `screenBackdrop` itself, which sizes the
        // canvas to the whole page (1.0.37). (1.0.39) The 1.0.37
        // round put `.listRowBackground(Color.clear)` on the
        // List itself; that never reaches the rows — the
        // modifier belongs on the row — so on device the header
        // and the tracks still rendered as white boxes with
        // hairline separators (Jack 2026-12-08 15:39 HST).
        // (1.0.40) The 1.0.39 fix put the modifiers on the
        // Section instead; CI plugin-ios rejected that (Build
        // #255), so they now sit on each row / ForEach.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ThemeBackdrop(settings: viewModel.settingsStore.settings) }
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
        // No catalog serves this platform's collections (Kuwo /
        // Migu / extensions have search only, no collection
        // endpoint): that is a failed load, not a silent empty
        // list — the error state above says so.
        guard let source else {
            loadFailed = true
            return
        }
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
    /// effort — a miss simply leaves the header as it is. The
    /// match must be the same album (Yingxia's `cover()` guard):
    /// a compilation or live album with a similar name must not
    /// stand in for the studio album, so the title has to match
    /// after normalizing (the search already ranks by title).
    private func loadAppleEnrichment() async {
        guard collection.kind == .album,
              collection.year == nil else { return }
        let query = ([collection.title] + [collection.subtitle].compactMap { $0 }).joined(separator: " ")
        guard !query.isEmpty else { return }
        let matches = (try? await AppleMusicCatalog().searchAlbums(query)) ?? []
        let wanted = SourcedSearch.normalize(collection.title)
        if let match = matches.first(where: { SourcedSearch.normalize($0.title) == wanted }) {
            apple = match
        }
    }

    // MARK: Play / save / download

    private func playAll() {
        playTracks(from: 0)
    }

    /// Shuffle play (1.0.42): the whole list is shuffled, first
    /// track random — Yingxia `MusicQueue.shuffled(tracks)`
    /// (`MusicQueue.swift:22-26`). (The old version played track
    /// 0 first and only shuffled the rest.)
    private func playShuffled() {
        guard !tracks.isEmpty else { return }
        let playlist = SavedPlaylist(
            playlistId: "collection-\(collection.id)",
            title: collection.title,
            sourceInput: "",
            isComplete: true,
            tracks: tracks,
            source: tracks.first?.source
        )
        viewModel.player.playShuffled(playlist: playlist)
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

    /// Download every track in order, one at a time. A single
    /// failure only marks the player's error key; the rest still
    /// download.
    private func downloadAll() {
        guard !isDownloading else { return }
        isDownloading = true
        Task {
            for track in tracks {
                await viewModel.player.download(track: track)
            }
            isDownloading = false
        }
    }

    private func saveToShelf() async {
        if await viewModel.saveSourcedPlaylist(title: collection.title, tracks: tracks) {
            saveMessageKey = "search.saved"
        } else {
            saveMessageKey = "search.saveFailed"
        }
    }
}
