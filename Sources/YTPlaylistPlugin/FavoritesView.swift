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
        // (1.0.47) Yingxia's container, not a List:
        // `MusicLikedView` (`MusicView.swift:1021`) is a ScrollView
        // + LazyVStack with `.pageContainer()` (16pt gutter,
        // maxWidth 1240). A List row here is only ~361pt wide — the
        // List respects the Duo side bar's safe area, while Yingxia's
        // ScrollView lays out on the full 466pt window — so even
        // Yingxia's own button widths (374pt) would not fit, and
        // ours wrapped. The ScrollView gives 434pt of room; the
        // same change also removes the List's ~37pt of section
        // spacing that pushed the first row 62.7pt below the header
        // (Yingxia: 27.7pt — 20 header padding + 2 stack spacing +
        // 6 row padding). The pinned search field, title, sheet and
        // task attach to the ScrollView exactly as they did to the
        // List (`PushedSearchField` is a plain `safeAreaInset`
        // modifier, no List needed).
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
            // Yingxia `MusicLayout.rowSpacing` = 2
            // (`MusicView.swift:387`).
            // Page header — Yingxia `MusicLikedView.header`: VStack
            // spacing 14, count `.subheadline` monospacedDigit
            // secondary, then the buttons in an HStack spacing 10,
            // all disabled while the shown list is empty.
                VStack(alignment: .leading, spacing: 14) {
                    Text(String(format: L.string("home.likedSongsCount"), filteredTracks.count))
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Button {
                            playFiltered(from: 0)
                        } label: {
                            ControlButtonLabel(title: L.string("collection.play"), systemImage: "play.fill")
                        }
                        // Yingxia `.controlButton(prominent:)`: the
                        // prominent Play button is tinted with the theme
                        // accent (`Brand.accent`).
                        .buttonStyle(GlassButtonStyle(prominent: true, tint: viewModel.settingsStore.settings.themeAccent))
                        .disabled(filteredTracks.isEmpty)
                        Button {
                            playShuffledFiltered()
                        } label: {
                            ControlButtonLabel(title: L.string("collection.shuffle"), systemImage: "shuffle")
                        }
                        .buttonStyle(GlassButtonStyle())
                        .disabled(filteredTracks.isEmpty)
                        Button {
                            viewModel.player.enqueue(tracks: filteredTracks)
                        } label: {
                            ControlButtonLabel(title: L.string("search.enqueue"), systemImage: "text.line.last.and.arrowtriangle.forward")
                        }
                        .buttonStyle(GlassButtonStyle())
                        .disabled(filteredTracks.isEmpty)
                    }
                    // (1.0.48) `.fixedSize()` is Yingxia's own
                    // (`MusicLikedView.header`, `MusicView.swift:1306`):
                    // without it the narrow host column (the Duo
                    // side bar takes ~84pt of the 466pt window)
                    // compresses the row and the rightmost label
                    // truncates — Jack's 1.0.47 report. The 1.0.44
                    // hazard (labels measuring ~zero width under
                    // `.fixedSize()`) was a List row: this page is
                    // a ScrollView + LazyVStack like Yingxia's, so
                    // the HStack takes its ideal width and every
                    // label renders in full.
                    .fixedSize()
                }
                // Yingxia's header carries `.padding(.bottom, 20)`
                // before the first row.
                .padding(.bottom, 20)

            if viewModel.favorites.tracks.isEmpty {
                    emptyState(symbol: "heart", title: L.string("favorites.noSongs"), message: L.string("favorites.noSongsMessage"), settings: viewModel.settingsStore.settings)
            } else if filteredTracks.isEmpty {
                    emptyState(symbol: "magnifyingglass", title: L.string("favorites.noMatchingSongs"), message: nil, settings: viewModel.settingsStore.settings)
            } else {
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
                    // (1.0.47) No `.onDelete` here any more:
                    // swipe-to-delete is a List feature, and
                    // Yingxia's liked page unlikes from the row's
                    // menu or on its page (`MusicView.swift:1042-1050`)
                    // — the menu's Unlike stays, as before. A
                    // ScrollView has no separators or row backgrounds
                    // to clear, so the `.listRowBackground` /
                    // `.listRowSeparator` modifiers are gone with the
                    // List.
                }
            }
            // Yingxia `pageContainer` (`GlassKit.swift:735-740`): 16pt
            // on all sides, content capped at 1240pt wide.
            .padding(16)
            .frame(maxWidth: 1240)
            .frame(maxWidth: .infinity)
        }
        // The theme canvas (1.0.35, Yingxia `screenBackdrop`): the
        // ScrollView sits on it directly — no List, so no opaque
        // section cards and no separators to clear.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ThemeBackdrop(settings: viewModel.settingsStore.settings) }
        .modifier(PushedSearchField(query: $filter, prompt: L.string("favorites.searchPlaceholder")))
        .navigationTitle(L.string("home.likedSongs"))
        .navigationBarTitleDisplayMode(.inline)
        // (1.0.54) Yingxia `musicPlayerInset`: this page carries its own strip inset.
        .alohaPlayerInset(player: viewModel.player)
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
    /// The collection whose page is open (1.0.47): a Button +
    /// `.navigationDestination`, NOT a NavigationLink. A List draws
    /// its own disclosure chevron beside every NavigationLink row,
    /// which stacked on top of the hand-drawn chevron Yingxia's
    /// `MusicCollectionRow` draws (`MusicView.swift:817`) and showed
    /// as a double `>>` on device (Jack 2026-12-08). With no
    /// NavigationLink in the row the system draws nothing, and only
    /// Yingxia's single hand-drawn chevron remains. Same pattern as
    /// `appleAlbumDestination` in `MusicSearchView`.
    @State private var selectedCollection: MusicCollection?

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
                    emptyState(symbol: "heart", title: L.string("favorites.noCollections"), message: L.string("favorites.noCollectionsMessage"), settings: viewModel.settingsStore.settings)
                }
            } else {
                Section {
                    ForEach(viewModel.favorites.collections) { collection in
                        Button {
                            selectedCollection = collection
                        } label: {
                            // Yingxia `MusicCollectionRow`
                            // (`MusicView.swift:801-830`): HStack gap 14,
                            // 48pt art, VStack spacing 3, title
                            // `.headline`, subtitle `.subheadline`
                            // secondary, chevron `.subheadline`
                            // semibold tertiary at :817, row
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
                                        .foregroundStyle(.primary)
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
                            // (1.0.116) Same class as the My
                            // Playlists row: Yingxia's collection
                            // row label carries
                            // `.contentShape(Rectangle())`
                            // (`App/MusicView.swift:857`, MusicCollectionRow),
                            // so the Spacer gap opens the page too.
                            .contentShape(Rectangle())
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
                    // (1.0.47) Yingxia's collection-row rhythm
                    // (`MusicView.swift:387,801-830`): 2pt between
                    // rows, 6pt above and below, so cover to cover
                    // is 6 + 2 + 6 = 14pt. A List stacks its rows at
                    // 0, so each row takes 1pt of inset top and
                    // bottom (6 + 1 + 1 + 6 = 14pt).
                    // Leading/trailing 16 is `Layout.gutter`.
                    .listRowInsets(EdgeInsets(top: 1, leading: 16, bottom: 1, trailing: 16))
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
        // (1.0.54) Yingxia `musicPlayerInset`: this page carries its own strip inset.
        .alohaPlayerInset(player: viewModel.player, contentGap: 16)
        .navigationDestination(isPresented: Binding(
            get: { selectedCollection != nil },
            set: { if !$0 { selectedCollection = nil } }
        )) {
            if let collection = selectedCollection {
                MusicCollectionView(collection: collection, viewModel: viewModel)
            }
        }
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
/// and filtered-out `EmptyResults` do. The tone's colours are
/// themed, not fixed: neutral's disc tint is `Brand.cyan` and
/// problem's is `Brand.amber` (`StateViews.swift:13-20`), and
/// problem's dark ink IS `Brand.amber` (`:22-27`) — the old
/// `.orange` / `Color.orange` / `Color.cyan` here were the
/// system's colours, wrong under a mixed theme (and, for the
/// problem tone, wrong even in Classic: amber is golden
/// 1.0/0.76/0.30, not orange). `settings` supplies them; nil
/// keeps the standard decor colours, so call sites without a
/// settings store (the search page) still compile — they
/// should pass their settings too (see the handoff).
func emptyState(symbol: String, title: String, message: String?, problem: Bool = false,
                actionTitle: String? = nil, actionSymbol: String = "arrow.counterclockwise",
                actionPerform: (() -> Void)? = nil, settings: PluginSettings? = nil,
                /// Multi-line or lengthy technical text kept behind "Show details", as Yingxia's `ErrorState`
                /// does (`StateViews.swift:120-140`) — the card shows the summarized message, the raw text stays
                /// one tap away. Empty means no disclosure.
                details: String? = nil,
                /// The action button is disabled while the page is busy retrying, as Yingxia's `ErrorState` does
                /// (`StateViews.swift:210-243` — `retry` with `busy`).
                actionDisabled: Bool = false) -> some View {
    // Yingxia `StateTone` (`StateViews.swift:13-27`): neutral
    // ink is fixed (deep blue light / light blue dark), the
    // disc tints and the problem ink are the theme's decor
    // colours (`Brand.cyan` / `Brand.amber`).
    let amber = settings?.themeAmber ?? ThemeRegions.standardDecor[3]
    let cyan = settings?.themeCyan ?? ThemeRegions.standardDecor[0]
    return VStack(spacing: 16) {
        Image(systemName: symbol)
            .font(.system(size: 76 * 0.4, weight: .semibold))
            .foregroundStyle(
                problem
                    ? Color(light: Color(red: 0.88, green: 0.38, blue: 0.14), dark: amber)
                    : Color(light: Color(red: 0.20, green: 0.36, blue: 0.88), dark: Color(red: 0.62, green: 0.84, blue: 1.0))
            )
            .frame(width: 76, height: 76)
            .glassSurface(.regular.tint((problem ? amber : cyan).opacity(0.08)), in: Circle())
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
            .disabled(actionDisabled)
        }
        if let details, !details.isEmpty {
            EmptyStateDetails(details: details)
        }
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 40)
    .padding(.horizontal, 16)
    .listRowBackground(Color.clear)
    .listRowSeparator(.hidden)
}

/// The technical text behind "Show details" on an error card — Yingxia `StateMessage`'s details
/// (`StateViews.swift:120-140`): monospaced caption text in a glass box, up to 180pt tall, as the search page's
/// failure state does (`MusicSearchView.swift:1624-1640`).
private struct EmptyStateDetails: View {
    let details: String
    @State private var shown = false

    var body: some View {
        VStack(spacing: 12) {
            Button { withAnimation(.smooth(duration: 0.25)) { shown.toggle() } } label: {
                HStack(spacing: 6) {
                    Text(L.string(shown ? "search.hideDetails" : "search.showDetails"))
                    Image(systemName: "chevron.down").font(.caption2.weight(.bold)).rotationEffect(.degrees(shown ? 180 : 0))
                }
                .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .glassSurface(.regular.interactive(), in: Capsule()).contentShape(Capsule())
            }
            .buttonStyle(.plain)
            if shown {
                ScrollView {
                    Text(details).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                        .padding(16)
                }
                .frame(maxHeight: 180)
                .glassSurface(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .frame(maxWidth: 560)
            }
        }
    }
}
