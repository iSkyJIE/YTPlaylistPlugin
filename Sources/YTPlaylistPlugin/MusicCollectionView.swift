import SwiftUI

// MARK: - Collection page (album / playlist / chart, 1.0.9 spec §5)
//
// The tracks of one collection, fetched when the page opens from
// the collection's own catalog (QQ or NetEase). Header (Yingxia
// `MusicCollectionView.header`, MusicView.swift:868-889): 150pt
// cover, purple kind word ("Album" / "Playlist"), title
// .title2.bold (at most 2 lines), a details line (.subheadline,
// at most 3 lines: subtitle · track count · year · platform),
// then Play / Shuffle / Download / Like (icon only) in a row
// spaced 10. The page is a ScrollView + LazyVStack, exactly as
// Yingxia's (`MusicView.swift:1027-1028`) — it was a List until
// 1.0.52, and the List row kept the header title and details on
// one truncated line on device. Tracks are numbered song rows;
// when Apple Music has data for the album, an About section
// (title + facts) follows.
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
        // (1.0.52) Yingxia `MusicCollectionView`
        // (`MusicView.swift:1027-1028`): ScrollView +
        // LazyVStack, spacing `MusicLayout.rowSpacing` = 2
        // (`MusicView.swift:404`). This page was a List until
        // 1.0.52 — and the List row is what kept the header
        // title and details on one truncated line (Jack
        // 2026-12-08 23:16 HST, QQ playlist "粤语男声，把爱你哼
        // 成歌": ours "粤语男声，把爱…", Yingxia's 2 lines).
        // The 1.0.48 caps (title 3, details 4) ARE in the
        // binary — fresh-clone verified against main — and
        // every collection route renders this one view, yet on
        // device the text never wrapped; no clamp exists in
        // this file or its ancestors. The List is the single
        // structural deviation from Yingxia here, and the
        // 1.0.47 liked page proved the same List-row
        // measurement divergence on this device (its List row
        // measured ~361pt against the ScrollView's 434pt). With
        // Yingxia's container the text column gets a wrapping
        // width, so the caps go back to Yingxia's 2 and 3.
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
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
                                // Yingxia's 2 (`MusicView.swift:1106`),
                                // restored in 1.0.52: the 1.0.48 cap of
                                // 3 was for the List row's narrower
                                // column, and it never made the text
                                // wrap — the List was the constraint,
                                // not the cap. In Yingxia's ScrollView
                                // container this title shows in 2 lines.
                                .lineLimit(2)
                            Text(detailsText)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                // Yingxia's 3 (`MusicView.swift:1107`),
                                // restored in 1.0.52, same reason.
                                .lineLimit(3)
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
                    // Yingxia's header button row takes
                    // `.fixedSize()` (`MusicView.swift:1124`): in
                    // the ScrollView it measures at ideal width,
                    // as the liked page's header does since 1.0.48
                    // (Jack's 1.0.47 report). The 1.0.44 hazard was
                    // a List row; this page is a ScrollView now.
                    .fixedSize()
                    .disabled(tracks.isEmpty)
                }
                // (1.0.47) The 24pt below the header that Yingxia's
                // `MusicCollectionView.header` carries
                // (`MusicView.swift:868-889`). Header to first
                // numbered row is 24 + 2 (stack spacing) + 10 (the
                // row's own padding) = 36pt, exactly Yingxia's
                // 24 + 2 + 10 = 36pt — the List version measured
                // 37pt (its 1pt row insets stood in for the 2pt
                // stack spacing).
                .padding(.bottom, 24)
                // NO "+ 保存到收藏歌单" row (1.0.44): Yingxia's
                // `MusicCollectionView` body (`MusicView.swift:871-895`)
                // has header, loading spinner, error state, tracks and
                // About — no save row. Saving a collection exists in
                // Yingxia only behind a DEBUG flag (`qaMusicSaveCollection`,
                // `MusicView.swift:921-924`). The collection can still be
                // liked (heart) and its tracks downloaded (Download) — the
                // row was invented UI with no Yingxia source, so it goes.
            // (1.0.52) No List any more: a ScrollView has no
            // separators or row backgrounds to clear, so the
            // `.listRowBackground` / `.listRowSeparator`
            // modifiers are gone with it — and no white boxes,
            // as in Yingxia's ScrollView page
            // (`MusicCollectionView`, MusicView.swift:854).

            if isLoading, tracks.isEmpty {
                // Yingxia `MusicCollectionView`
                // (`MusicView.swift:881`): a bare spinner,
                // full width, 60 above and below — no label.
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 60)
            } else if loadFailed, tracks.isEmpty {
                Label(L.string("collection.loadFailed"), systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                // Yingxia shows an `ErrorState` with retry
                // (`MusicView.swift:878-884`): a failed load
                // is retried from here, not by leaving the page.
                Button(L.string("collection.retry")) {
                    Task { await loadTracks() }
                }
            } else if !tracks.isEmpty {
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
                    // (1.0.52) Yingxia's row rhythm
                    // (`MusicView.swift:387,521`): the LazyVStack
                    // holds the rows 2pt apart and a numbered row
                    // carries 10pt above and below, so cover to
                    // cover is 10 + 2 + 10 = 22pt — exactly Yingxia's.
                    // The List version faked the 2pt with 1pt of row
                    // inset top and bottom (10 + 1 + 1 + 10 = 22pt);
                    // the stack's own spacing is the 2pt now.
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
            }
        }
        // Yingxia `pageContainer` (`GlassKit.swift:735-740`): 16pt
        // on all sides, content capped at 1240pt wide — same as
        // the liked page since 1.0.47.
        .padding(16)
        .frame(maxWidth: 1240)
        .frame(maxWidth: .infinity)
        }
        // The theme canvas (1.0.35, Yingxia `screenBackdrop`):
        // the ScrollView sits on it directly — no List, so no
        // opaque section cards and no separators to clear.
        // (1.0.52) The `.listStyle` / `.listSectionSpacing` /
        // `.scrollContentBackground` modifiers are gone with the
        // List; the stack's own spacing is the 2pt now.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ThemeBackdrop(settings: viewModel.settingsStore.settings) }
        .navigationTitle(collection.title)
        .navigationBarTitleDisplayMode(.inline)
        // (1.0.54) Yingxia `musicPlayerInset`: this page carries its own strip inset.
        .alohaPlayerInset(player: viewModel.player)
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
            // (1.0.54, Task G) An empty answer is a failed load, not
            // an empty page: the body below has no branch for
            // empty+idle, so it used to render the header and
            // nothing else — the blank page Jack reported.
            loadFailed = tracks.isEmpty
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
        viewModel.player.playShuffled(playlist: playlist, collection: collection)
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
        viewModel.player.play(playlist: playlist, at: index, collection: collection)
    }

    /// Enqueue every track, in order (1.0.76): `download(track:)`
    /// only queues now, so this loop returns at once and the queue
    /// fetches two at a time. A single failure only marks that
    /// song failed in the queue; the rest still download. (The
    /// local flag still guards a double tap while the loop runs.)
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
