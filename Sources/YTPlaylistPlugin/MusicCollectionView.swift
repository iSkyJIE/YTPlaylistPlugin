import SwiftUI

// MARK: - Collection page (album / playlist / chart, 1.0.9 spec §5)
//
// The tracks of one collection, fetched when the page opens from
// the collection's own catalog (QQ or NetEase). Header (Yingxia
// `MusicCollectionView.header`, MusicView.swift:868-889): 150pt
// cover, purple kind word ("Album" / "Playlist"), title
// .title2.bold (Yingxia: at most 2 lines — this plugin caps at 3,
// see the header; a long title needs the third line on the
// host's narrower column), a details line (.subheadline,
// Yingxia: at most 3 lines — this plugin caps at 4, same reason:
// subtitle · track count · year · platform), then Play / Shuffle /
// Download / Like (icon only) in a row spaced 10. Tracks are numbered song rows; when Apple Music has
// data for the album, an About section (title + facts) follows.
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
                // Yingxia `MusicCollectionView.header`
                // (`MusicView.swift:868-889`): the art row and
                // the button row in one VStack, spacing 18, with
                // 24 below the header. The art row is centered,
                // the art-to-text gap is `MusicLayout.gap * 1.4`
                // (14 * 1.4 = 19.6), the text stack spacing is 8,
                // the details are `.subheadline` with at most 3
                // lines, and the button row spacing is 10. The
                // cover's corner radius is `MusicArtwork`'s
                // default (`MusicMiniPlayer.swift:36`):
                // max(4, 150 * 0.12) = 18.
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .center, spacing: 19.6) {
                        if let cover = collection.artworkURL {
                            AsyncImage(url: cover) { image in
                                image.resizable().scaledToFill()
                            } placeholder: {
                                Color.secondary.opacity(0.2)
                            }
                            .frame(width: 150, height: 150)
                            .clipShape(RoundedRectangle(cornerRadius: 18))
                        } else {
                            Image(systemName: collection.kind == .album ? "opticaldisc" : "music.note.list")
                                .font(.largeTitle)
                                .foregroundStyle(.secondary)
                                .frame(width: 150, height: 150)
                                .background(Color.secondary.opacity(0.2))
                                .clipShape(RoundedRectangle(cornerRadius: 18))
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L.string(collection.kind == .album ? "collection.album" : "collection.playlist"))
                                .font(.caption)
                                .fontWeight(.semibold)
                                .foregroundStyle(viewModel.settingsStore.settings.themeAccent)
                            Text(collection.title)
                                .font(.title2.bold())
                                // (1.0.48) Cap 3, not Yingxia's 2
                                // (`MusicView.swift:1106`): Yingxia's
                                // 2 lines presume its ~264pt text
                                // column; the plugin's column is
                                // ~160-180pt (the Duo side bar takes
                                // ~84pt of the 466pt window), so the
                                // same long title needs a third line
                                // to show in full. The cap is a
                                // maximum, not a forced count — a
                                // title that fits in 2 still shows 2.
                                .lineLimit(3)
                            Text(detailsText)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                // (1.0.48) Cap 4, not Yingxia's 3
                                // (`MusicView.swift:1107`), for the
                                // same narrow-column reason.
                                .lineLimit(4)
                        }
                    }
                    HStack(spacing: 10) {
                        Button {
                            playAll()
                        } label: {
                            ControlButtonLabel(title: L.string("collection.play"), systemImage: "play.fill")
                        }
                        // Yingxia `.controlButton(prominent:)`:
                        // the prominent Play button is tinted with
                        // the theme accent (`Brand.accent`).
                        .buttonStyle(GlassButtonStyle(prominent: true, tint: viewModel.settingsStore.settings.themeAccent))
                        Button {
                            playShuffled()
                        } label: {
                            ControlButtonLabel(title: L.string("collection.shuffle"), systemImage: "shuffle")
                        }
                        .buttonStyle(GlassButtonStyle())
                        // Yingxia `MusicDownloadButton`
                        // (`MusicDownloadsView.swift:505`): an
                        // icon-only control button —
                        // `arrow.down.circle`, the dotted circle
                        // while it runs. (Yingxia also shows a
                        // checkmark "Cached" state once every
                        // track is saved; this plugin's store has
                        // no per-track lookup, so that state has
                        // no port — see the handoff.)
                        Button {
                            downloadAll()
                        } label: {
                            Label(L.string("collection.download"), systemImage: isDownloading ? "arrow.down.circle.dotted" : "arrow.down.circle")
                                .labelStyle(.iconOnly)
                        }
                        .buttonStyle(GlassButtonStyle())
                        .disabled(isDownloading)
                        // Yingxia `MusicCollectionLikeButton`
                        // (`MusicView.swift:660`, iconOnly):
                        // heart / heart.fill in a control button,
                        // no colour of its own.
                        Button {
                            Task { await viewModel.toggleLike(collection: collection) }
                        } label: {
                            Label(L.string(viewModel.isLikedSync(collection: collection) ? "favorites.unlike" : "favorites.like"), systemImage: viewModel.isLikedSync(collection: collection) ? "heart.fill" : "heart")
                                .labelStyle(.iconOnly)
                        }
                        .buttonStyle(GlassButtonStyle())
                        .accessibilityLabel(L.string(viewModel.isLikedSync(collection: collection) ? "favorites.unlike" : "favorites.like"))
                    }
                    // NO `.fixedSize()` here (1.0.48): Yingxia's
                    // header (`MusicCollectionView.header`,
                    // `MusicView.swift:1124`) has it, but this page
                    // is a List and under `.fixedSize()` in a List
                    // row the Liquid Glass buttons measure their
                    // labels at ~zero width (1.0.44, Jack's 1.0.43
                    // screenshot). Play / Shuffle are short labels
                    // (~210pt together) and fit the row; the
                    // liked page's ScrollView header is the one
                    // that takes `.fixedSize()`.
                    .disabled(tracks.isEmpty)
                }
                // (1.0.47) The 24pt below the header that Yingxia's
                // `MusicCollectionView.header` carries
                // (`MusicView.swift:868-889`) — the comment above
                // always claimed it, but no padding existed, so the
                // first track sat ~25pt too high. Numbered rows
                // carry 10pt of their own padding, so header to
                // first row is 24 + 2 + 1 + 10 = 37pt (Yingxia:
                // 24 + 2 + 10 = 36pt). The row's own insets are
                // 0 vertical (they must not add to the 24) and 16
                // horizontal, so the header lines up with the
                // 16-inset track rows below it.
                .padding(.bottom, 24)
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                // NO "+ 保存到收藏歌单" row (1.0.44): Yingxia's
                // `MusicCollectionView` body (`MusicView.swift:871-895`)
                // has header, loading spinner, error state, tracks and
                // About — no save row. Saving a collection exists in
                // Yingxia only behind a DEBUG flag (`qaMusicSaveCollection`,
                // `MusicView.swift:921-924`). The collection can still be
                // liked (heart) and its tracks downloaded (Download) — the
                // row was invented UI with no Yingxia source, so it goes.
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
                    // Yingxia `MusicCollectionView`
                    // (`MusicView.swift:881`): a bare spinner,
                    // full width, 60 above and below — no label.
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 60)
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
                                // Yingxia `MusicTrackRow`'s menu
                                // (`MusicView.swift:526-545`): Like,
                                // Play Next, Add to Up Next, Add to
                                // Playlist, Go to Artist, Go to
                                // Album, Play MV, then Download.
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
                    // (1.0.47) Yingxia's row rhythm
                    // (`MusicView.swift:387,521`): the LazyVStack
                    // holds the rows 2pt apart and a numbered row
                    // carries 10pt above and below, so cover to
                    // cover is 10 + 2 + 10 = 22pt. A List stacks its
                    // rows at 0, so each row takes 1pt of inset top
                    // and bottom — the two insets stand in for
                    // Yingxia's 2pt stack spacing (10 + 1 + 1 + 10
                    // = 22pt). Leading/trailing 16 is
                    // `Layout.gutter` (`GlassKit.swift:627`).
                    .listRowInsets(EdgeInsets(top: 1, leading: 16, bottom: 1, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }

            // Yingxia `MusicAppleAlbumAbout`
            // (`MusicAppleViews.swift:66-96`): after the songs, an
            // "About" title (`.title3.bold`) and the facts as
            // `.footnote` secondary, with 28 above. Apple's
            // notes, label, copyright and credit link have no
            // port — the iTunes lookup returns none of them —
            // so the section is the title and the facts this
            // plugin has (genre, year), and it is hidden when
            // there is neither.
            if let apple, apple.genre != nil || apple.year != nil {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L.string("collection.about"))
                            .font(.title3.bold())
                        if let genre = apple.genre {
                            Text(genre)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        if let year = apple.year {
                            Text(year)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 28)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
        }
        // No section cards (1.0.12): Yingxia's collection page
        // lays the header, actions and tracks straight on the
        // page background — the default inset-grouped List drew
        // the header as a white rounded card.
        .listStyle(.plain)
        // (1.0.47) Yingxia's sections sit 2pt apart
        // (`MusicLayout.rowSpacing`, `MusicView.swift:387`): the
        // List default put ~37pt between the header section and
        // the first track (the liked page measured 62.7pt from
        // buttons to first cover; Yingxia: 27.7pt). With the
        // header's 24pt bottom padding, the 2pt section spacing
        // and the first row's 1pt top inset, header to first
        // numbered row is 24 + 2 + 1 + 10 = 37pt (Yingxia 36pt).
        .listSectionSpacing(2)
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

    /// Play a row's MV (same pattern as the search page):
    /// the player only plays the MV of the current track, so a
    /// non-playing row starts playing first and its MV opens
    /// once the track is current.
    private func playMusicVideo(for track: PlaylistTrack, at index: Int) {
        if viewModel.player.currentTrack?.videoId == track.videoId {
            viewModel.player.openMusicVideo()
            return
        }
        playTracks(from: index)
        Task {
            try? await Task.sleep(for: .milliseconds(800))
            if viewModel.player.currentTrack?.videoId == track.videoId {
                viewModel.player.openMusicVideo()
            }
        }
    }
}
