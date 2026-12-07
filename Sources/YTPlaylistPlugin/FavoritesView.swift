import SwiftUI

// MARK: - Favorites ("喜欢")
//
// Liked songs (tap to play, swipe to unlike) and liked collections
// (a shelf of cards, like the home shelf). The list comes from the
// view model's published favorites, reloaded whenever a like
// toggles anywhere (track rows, collection pages, Now Playing).

struct FavoritesView: View {
    @ObservedObject var viewModel: YTPlaylistViewModel

    var body: some View {
        List {
            if !viewModel.favorites.tracks.isEmpty {
                Section {
                    ForEach(Array(viewModel.favorites.tracks.enumerated()), id: \.element.id) { index, track in
                        favoriteRow(track)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                viewModel.playFavorites(from: index)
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
                        let tracks = offsets.map { viewModel.favorites.tracks[$0] }
                        Task {
                            for track in tracks {
                                await viewModel.toggleLike(track: track)
                            }
                        }
                    }
                } header: {
                    Text(String(format: L.string("favorites.songsHeader"), viewModel.favorites.tracks.count))
                }
            }

            if !viewModel.favorites.collections.isEmpty {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(viewModel.favorites.collections) { collection in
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

            if viewModel.favorites.tracks.isEmpty, viewModel.favorites.collections.isEmpty {
                Section {
                    Text(L.string("favorites.empty"))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(L.string("favorites.title"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await viewModel.reloadFavorites()
        }
    }

    private func favoriteRow(_ track: PlaylistTrack) -> some View {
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
