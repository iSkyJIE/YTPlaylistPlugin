import SwiftUI

// MARK: - Liked Songs / Liked Albums & Playlists (1.0.40 split)
//
// Jack 2026-12-08 16:27 HST: the old single `FavoritesView` lumped
// liked songs and liked collections into one page with no
// categorization. Yingxia has two separate pages — `MusicLikedView`
// (`MusicView.swift:1021`, "Liked Songs") and
// `MusicLikedCollectionsView` (:731, "Liked Albums & Playlists") —
// reached by their own home links, so this file now holds the two
// pages separately. Both keep the 1.0.37/1.0.39 theme treatment
// (plain transparent List, clear rows, canvas) and the 1.0.40
// Build #255 correction (row modifiers on the row/ForEach,
// never on a Section).

// MARK: Liked Songs

/// Liked songs only — Yingxia's `MusicLikedView`
/// (`MusicView.swift:1021`): page header with the count and
/// Play / Shuffle / Add to Up Next, then the songs as
/// `MusicTrackRow`s (tap to play the shown list from the row).
/// Search is Yingxia's `musicLikedSearch` (`MusicView.swift:1114`):
/// a pinned Liquid Glass field on iOS 26+, the system
/// `.searchable` drawer below (the shared `PushedSearchField`).
/// Empty states are Yingxia's `EmptyResults` (symbol + title +
/// message); the row's own heart button is the unlike affordance
/// (the row menu also has Unlike), as in Yingxia.
struct LikedSongsView: View {
    @ObservedObject var viewModel: AlohaViewModel
    @State private var filter = ""
    /// The track offered to "Add to playlist" from a row's menu.
    @State private var addToPlaylistTrack: PlaylistTrack?

    /// Liked songs matching the search field. Yingxia
    /// `MusicTrack.matches` (`MusicModels.swift:86-92`): every
    /// word of the query must appear somewhere in the title,
    /// the album, or the artists — so "周杰伦 稻香" and a
    /// bare album name both find the track.
    private var filteredTracks: [PlaylistTrack] {
        let text = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return viewModel.favorites.tracks }
        let words = SourcedSearch.normalize(text).split(separator: " ").map(String.init)
        guard !words.isEmpty else { return viewModel.favorites.tracks }
        return viewModel.favorites.tracks.filter { track in
            let haystack = [
                SourcedSearch.normalize(track.title),
                track.album.map { SourcedSearch.normalize($0) } ?? "",
                track.artist.map { SourcedSearch.normalize($0) } ?? "",
            ].joined(separator: " ")
            return words.allSatisfy { haystack.contains($0) }
        }
    }

    var body: some View {
        List {
            // Page header — Yingxia `MusicLikedView.header`: VStack
            // spacing 14, count `.subheadline` monospacedDigit
            // secondary, then the buttons in an HStack spacing 10,
            // all disabled while the shown list is empty.
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    Text(String(format: L.string("home.likedSongsCount"), filteredTracks.count))
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Button {
                            playFiltered(from: 0)
                        } label: {
                            Label(L.string("collection.play"), systemImage: "play.fill")
                        }
                        // Yingxia `.controlButton(prominent:)`: the
                        // prominent Play button is tinted with the theme
                        // accent (`Brand.accent`).
                        .buttonStyle(GlassButtonStyle(prominent: true, tint: viewModel.settingsStore.settings.themeAccent))
                        .disabled(filteredTracks.isEmpty)
                        Button {
                            playShuffledFiltered()
                        } label: {
                            Label(L.string("collection.shuffle"), systemImage: "shuffle")
                        }
                        .buttonStyle(GlassButtonStyle())
                        .disabled(filteredTracks.isEmpty)
                        Button {
                            viewModel.player.enqueue(tracks: filteredTracks)
                        } label: {
                            Label(L.string("search.enqueue"), systemImage: "text.line.last.and.arrowtriangle.forward")
                        }
                        .buttonStyle(GlassButtonStyle())
                        .disabled(filteredTracks.isEmpty)
                    }
                    // NO `.fixedSize()` here (1.0.44): Yingxia's header
                    // (`MusicLikedView.header`, `MusicView.swift:1079`)
                    // has it, but Yingxia's page is a ScrollView +
                    // LazyVStack — its row proposes the full page width,
                    // so the buttons measure at their ideal width. This
                    // page is a List: its row proposes an unspecified
                    // width, and under `.fixedSize()` the Liquid Glass
                    // buttons measured their labels at ~zero width — the
                    // text wrapped one character per line and vanished,
                    // leaving tall icon-only ovals whose heights scaled
                    // with the label length (2/4/7 chars → ~57/97/150pt
                    // on Jack's 1.0.43 screenshot). 1.0.41 had no
                    // `.fixedSize()` and passed; the collection page's
                    // identical buttons without it render correctly in
                    // the same build. Without it the HStack takes its
                    // ideal width from the row's finite proposal, as in
                    // Yingxia's ScrollView.
                }
                // Yingxia's header carries `.padding(.bottom, 20)`
                // before the first row.
                .padding(.bottom, 20)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            if viewModel.favorites.tracks.isEmpty {
                Section {
                    emptyState(symbol: "heart", title: L.string("favorites.noSongs"), message: L.string("favorites.noSongsMessage"))
                }
            } else if filteredTracks.isEmpty {
                Section {
                    emptyState(symbol: "magnifyingglass", title: L.string("favorites.noMatchingSongs"), message: nil)
                }
            } else {
                Section {
                    ForEach(Array(filteredTracks.enumerated()), id: \.element.id) { index, track in
                        // Yingxia `MusicLikedView` (`MusicView.swift:1042-1050`):
                        // the row (with no favorite mark of its own) and
                        // the heart beside it, in an HStack spacing 10.
                        HStack(spacing: 10) {
                            MusicTrackRow(track: track, viewModel: viewModel, showsFavoriteMark: false)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    // Play the filtered list from this
                                    // row: the index is into the filtered
                                    // list, so play that list, not the
                                    // full favorites list.
                                    playFiltered(from: index)
                                }
                                .contextMenu {
                                    // Yingxia's row menu (`MusicView.swift:522-544`):
                                    // Unlike, Play Next, Add to Up Next,
                                    // Add to Playlist, View Artist,
                                    // View Album, then Download after a
                                    // divider.
                                    Button(role: .destructive) {
                                        Task { await viewModel.toggleLike(track: track) }
                                    } label: {
                                        Label(L.string("favorites.unlike"), systemImage: "heart.slash")
                                    }
                                    Button {
                                        viewModel.player.playNext(track: track)
                                    } label: {
                                        Label(L.string("search.playNext"), systemImage: "text.line.first.and.arrowtriangle.forward")
                                    }
                                    Button {
                                        viewModel.player.enqueue(track: track)
                                    } label: {
                                        Label(L.string("search.enqueue"), systemImage: "text.line.last.and.arrowtriangle.forward")
                                    }
                                    Button {
                                        addToPlaylistTrack = track
                                    } label: {
                                        Label(L.string("search.addToPlaylist"), systemImage: "text.badge.plus")
                                    }
                                    if let artist = track.artist, !artist.isEmpty {
                                        Button {
                                            viewModel.artistDestination = artist
                                        } label: {
                                            Label(L.string("artist.viewArtist"), systemImage: "music.mic")
                                        }
                                    }
                                    if MusicAlbumLookup.canLook(track) {
                                        Button {
                                            Task { await viewModel.openAlbum(for: track) }
                                        } label: {
                                            Label(L.string("collection.viewAlbum"), systemImage: "square.stack")
                                        }
                                    }
                                    Divider()
                                    Button {
                                        Task { await viewModel.player.download(track: track) }
                                    } label: {
                                        Label(L.string("search.download"), systemImage: "arrow.down.to.line")
                                    }
                                }
                            // Yingxia `FavoriteHeartButton`
                            // (`FavoriteControls.swift:4-25`): `.title3`,
                            // rose when liked, secondary when not.
                            Button {
                                Task { await viewModel.toggleLike(track: track) }
                            } label: {
                                Image(systemName: viewModel.isLikedSync(track: track) ? "heart.fill" : "heart")
                                    .font(.title3)
                                    .foregroundStyle(viewModel.isLikedSync(track: track) ? Color(red: 0.95, green: 0.38, blue: 0.42) : .secondary)
                            }
                            .buttonStyle(.plain)
                            .fixedSize()
                            .accessibilityLabel(L.string(viewModel.isLikedSync(track: track) ? "favorites.unlike" : "favorites.like"))
                        }
                    }
                    .onDelete { offsets in
                        // Capture the tracks first: each unlike
                        // reloads the published list, so indices
                        // would shift under a one-by-one loop.
                        let tracks = offsets.map { filteredTracks[$0] }
                        Task {
                            for track in tracks {
                                await viewModel.toggleLike(track: track)
                            }
                        }
                    }
                    // (1.0.40) Rows sit on the theme canvas: the
                    // background/separator modifiers live ON each
                    // row, never on the Section or the List — the
                    // 1.0.39 round put them on the Section and CI
                    // plugin-ios rejected them (Build #255). Yingxia's
                    // liked page has no white boxes at all — it is a
                    // ScrollView + LazyVStack on the canvas
                    // (`MusicLikedView`, MusicView.swift:1021), rows
                    // with no separators.
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
        }
        // The theme canvas (1.0.35, Yingxia `screenBackdrop`):
        // a plain List, so its rows stay transparent and the
        // canvas shows — the default grouped List drew opaque
        // section cards over it, and this page showed no theme
        // on device (Jack 2026-12-08 15:17 HST). The frame is
        // Yingxia's `screenBackdrop` itself, which sizes the
        // canvas to the whole page. (1.0.39) The 1.0.37 round
        // put `.listRowBackground(Color.clear)` on the List
        // itself; that never reaches the rows — the modifier
        // belongs on the row — so on device every section still
        // rendered as a white box with hairline separators
        // (Jack 2026-12-08 15:39 HST). (1.0.40) The 1.0.39 fix
        // put the modifiers on the Section instead; CI
        // plugin-ios rejected that (Build #255), so they now
        // sit on each row / ForEach.
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ThemeBackdrop(settings: viewModel.settingsStore.settings) }
        .modifier(PushedSearchField(query: $filter, prompt: L.string("favorites.searchPlaceholder")))
        .navigationTitle(L.string("home.likedSongs"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $addToPlaylistTrack) { track in
            AddToPlaylistSheet(track: track, viewModel: viewModel)
        }
        .task {
            await viewModel.reloadFavorites()
        }
    }

    /// Play the filtered liked songs from an index (an ephemeral
    /// playlist, never saved).
    private func playFiltered(from index: Int) {
        guard !filteredTracks.isEmpty else { return }
        let playlist = SavedPlaylist(
            playlistId: "favorites",
            title: L.string("home.likedSongs"),
            sourceInput: "",
            isComplete: true,
            tracks: filteredTracks,
            source: filteredTracks.first?.source
        )
        viewModel.player.play(playlist: playlist, at: index)
    }

    /// Shuffle play of the filtered liked songs (1.0.42): the
    /// whole list is shuffled, first track random — Yingxia
    /// `MusicQueue.shuffled(tracks)` (`MusicQueue.swift:22-26`).
    private func playShuffledFiltered() {
        guard !filteredTracks.isEmpty else { return }
        let playlist = SavedPlaylist(
            playlistId: "favorites",
            title: L.string("home.likedSongs"),
            sourceInput: "",
            isComplete: true,
            tracks: filteredTracks,
            source: filteredTracks.first?.source
        )
        viewModel.player.playShuffled(playlist: playlist)
    }
}

// MARK: Liked Albums & Playlists

/// Liked albums and playlists only — Yingxia's
/// `MusicLikedCollectionsView` (`MusicView.swift:731`): the liked
/// collections, newest first, as `MusicCollectionRow`s (tap opens
/// the collection page; unlike from the row's menu or on its page).
/// No search field and no Play/Shuffle: Yingxia's collections page
/// has neither.
struct LikedCollectionsView: View {
    @ObservedObject var viewModel: AlohaViewModel

    /// Yingxia `MusicCollectionRow.details()` (`MusicView.swift:863`):
    /// subtitle · "%lld songs" · year · platform, joined " · ".
    private func detailsText(_ collection: MusicCollection) -> String {
        var parts: [String] = []
        if let subtitle = collection.subtitle, !subtitle.isEmpty {
            parts.append(subtitle)
        }
        if let count = collection.trackCount {
            parts.append(String(format: L.string("home.tracksCount"), count))
        }
        if let year = collection.year {
            parts.append(year)
        }
        parts.append(L.platformName(collection.platform))
        return parts.joined(separator: " · ")
    }

    var body: some View {
        List {
            if viewModel.favorites.collections.isEmpty {
                Section {
                    emptyState(symbol: "heart", title: L.string("favorites.noCollections"), message: L.string("favorites.noCollectionsMessage"))
                }
            } else {
                Section {
                    ForEach(viewModel.favorites.collections) { collection in
                        NavigationLink {
                            MusicCollectionView(collection: collection, viewModel: viewModel)
                        } label: {
                            // Yingxia `MusicCollectionRow`
                            // (`MusicView.swift:674`): HStack gap 14,
                            // 48pt art, VStack spacing 3, title
                            // `.headline`, subtitle `.subheadline`
                            // secondary, chevron `.subheadline`
                            // semibold tertiary, row
                            // `.padding(.vertical, 6)`.
                            HStack(spacing: 14) {
                                if let cover = collection.artworkURL {
                                    AsyncImage(url: cover) { image in
                                        image.resizable().scaledToFill()
                                    } placeholder: {
                                        Color.secondary.opacity(0.2)
                                    }
                                    .frame(width: 48, height: 48)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                } else {
                                    // Yingxia `MusicCollectionRow`
                                    // (`MusicView.swift:677`): the artwork
                                    // placeholder is "square.stack" for an
                                    // album, "music.note.list" for a playlist.
                                    Image(systemName: collection.kind == .album ? "square.stack" : "music.note.list")
                                        .frame(width: 48, height: 48)
                                        .background(Color.secondary.opacity(0.2))
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                }
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(collection.title)
                                        .font(.headline)
                                        .lineLimit(1)
                                    Text(detailsText(collection))
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) {
                                Task { await viewModel.toggleLike(collection: collection) }
                            } label: {
                                Label(L.string("favorites.unlike"), systemImage: "heart.slash")
                            }
                        }
                    }
                    // Row modifiers on the ForEach, never on the
                    // Section — see the note on `LikedSongsView`.
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
        }
        // Same plain transparent List + theme canvas as the songs
        // page (1.0.35/1.0.37/1.0.39, Yingxia `screenBackdrop`).
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ThemeBackdrop(settings: viewModel.settingsStore.settings) }
        .navigationTitle(L.string("home.likedCollections"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await viewModel.reloadFavorites()
        }
    }
}

// MARK: - Shared empty state

/// Yingxia's `EmptyResults` (symbol + title + message), centred —
/// the shape `AlohaHomeView.emptyState` already uses. Shared by
/// both liked pages.
/// Yingxia's `EmptyResults` (`StateViews.swift:171`, section
/// scale): a 76pt glass disc with the symbol (`StateArt`,
/// `StateViews.swift:33`), title 20 semibold, message 15
/// secondary, spacing 16, padding vertical 40, horizontal the
/// 16pt gutter. The neutral disc ink is `StateTone`'s
/// (`StateViews.swift:22-27`); a failure uses the problem tone
/// with a Retry/Reset action button, as Yingxia's `ErrorState`
/// and filtered-out `EmptyResults` do.
func emptyState(symbol: String, title: String, message: String?, problem: Bool = false,
                actionTitle: String? = nil, actionSymbol: String = "arrow.counterclockwise",
                actionPerform: (() -> Void)? = nil) -> some View {
    VStack(spacing: 16) {
        Image(systemName: symbol)
            .font(.system(size: 76 * 0.4, weight: .semibold))
            .foregroundStyle(
                problem
                    ? Color(light: Color(red: 0.88, green: 0.38, blue: 0.14), dark: .orange)
                    : Color(light: Color(red: 0.20, green: 0.36, blue: 0.88), dark: Color(red: 0.62, green: 0.84, blue: 1.0))
            )
            .frame(width: 76, height: 76)
            .glassSurface(.regular.tint((problem ? Color.orange : Color.cyan).opacity(0.08)), in: Circle())
            .accessibilityHidden(true)
            .padding(.bottom, 6)
        VStack(spacing: 6) {
            Text(title)
                .font(.system(size: 20, weight: .semibold))
            if let message {
                Text(message)
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 420)
        if let actionTitle, let actionPerform {
            Button(action: actionPerform) {
                Label(actionTitle, systemImage: actionSymbol).padding(.horizontal, 8)
            }
            .buttonStyle(GlassButtonStyle())
            .padding(.top, 6)
        }
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 40)
    .padding(.horizontal, 16)
    .listRowBackground(Color.clear)
    .listRowSeparator(.hidden)
}
