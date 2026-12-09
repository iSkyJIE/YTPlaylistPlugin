import SwiftUI

// MARK: - Favorites ("喜欢", 1.0.9 spec §5)
//
// Liked songs (tap to play, swipe to unlike) and liked collections
// (a shelf of cards, like the home shelf). The list comes from the
// view model's published favorites, reloaded whenever a like
// toggles anywhere (track rows, collection pages, Now Playing).
// Top: a search box filtering the liked songs, the count, and
// Play / Shuffle over the filtered list. Each song row carries its
// own heart button beside the row.

struct FavoritesView: View {
    @ObservedObject var viewModel: AlohaViewModel
    @State private var filter = ""

    /// Liked songs matching the search box (title or artist).
    private var filteredTracks: [PlaylistTrack] {
        let text = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return viewModel.favorites.tracks }
        let wanted = SourcedSearch.normalize(text)
        return viewModel.favorites.tracks.filter { track in
            SourcedSearch.normalize(track.title).contains(wanted)
                || (track.artist.map { SourcedSearch.normalize($0).contains(wanted) } ?? false)
        }
    }

    /// Liked collections matching the search box (title).
    private var filteredCollections: [MusicCollection] {
        let text = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return viewModel.favorites.collections }
        let wanted = SourcedSearch.normalize(text)
        return viewModel.favorites.collections.filter { collection in
            SourcedSearch.normalize(collection.title).contains(wanted)
        }
    }

    var body: some View {
        List {
            Section {
                TextField(L.string("favorites.searchPlaceholder"), text: $filter)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                HStack(spacing: 12) {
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
                        playFiltered(from: 0)
                        viewModel.player.toggleShuffle()
                    } label: {
                        Label(L.string("collection.shuffle"), systemImage: "shuffle")
                    }
                    .buttonStyle(GlassButtonStyle())
                    .disabled(filteredTracks.isEmpty)
                }
            }
            // (1.0.39) Rows sit on the theme canvas: each
            // Section clears its rows and hides their
            // separators. Yingxia's liked page has no white
            // boxes at all — it is a ScrollView + LazyVStack
            // on the canvas (`MusicLikedView`,
            // MusicView.swift:1021), rows with no separators.
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            if !filteredTracks.isEmpty {
                Section {
                    ForEach(Array(filteredTracks.enumerated()), id: \.element.id) { index, track in
                        MusicTrackRow(track: track, viewModel: viewModel, showsLikeButton: true)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                // Play the filtered list from this
                                // row: the index is into the filtered
                                // list, so play that list, not the
                                // full favorites list.
                                playFiltered(from: index)
                            }
                            .contextMenu {
                                Button(role: .destructive) {
                                    Task { await viewModel.toggleLike(track: track) }
                                } label: {
                                    Label(L.string("favorites.unlike"), systemImage: "heart.slash")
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
                } header: {
                    Text(String(format: L.string("favorites.songsHeader"), filteredTracks.count))
                }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            if !filteredCollections.isEmpty {
                Section {
                    ScrollStrip {
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(filteredCollections) { collection in
                                NavigationLink {
                                    MusicCollectionView(collection: collection, viewModel: viewModel)
                                } label: {
                                    CollectionCard(collection: collection, width: 160)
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
                        }
                        .padding(.horizontal, 2)
                        .padding(.vertical, 2)
                    }
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                } header: {
                    Text(L.string("favorites.collectionsHeader"))
                }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            if filteredTracks.isEmpty, filteredCollections.isEmpty {
                Section {
                    Text(L.string("favorites.empty"))
                        .foregroundStyle(.secondary)
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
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
        // belongs on the row, here each Section — so on device
        // every section still rendered as a white box with
        // hairline separators (Jack 2026-12-08 15:39 HST).
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ThemeBackdrop(settings: viewModel.settingsStore.settings) }
        .navigationTitle(L.string("favorites.title"))
        .navigationBarTitleDisplayMode(.inline)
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
            title: L.string("favorites.title"),
            sourceInput: "",
            isComplete: true,
            tracks: filteredTracks,
            source: filteredTracks.first?.source
        )
        viewModel.player.play(playlist: playlist, at: index)
    }
}
