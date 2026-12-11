import SwiftUI

// MARK: - Liked artists (1.0.107)
//
// Yingxia `App/MusicLikedArtistsView.swift` (HEAD 1e1ac37, #5389):
// Like on an artist's page keeps them in Liked Artists on the home
// page, newest first, one tap from their songs. Yingxia syncs them
// over iCloud as liked songs do; this plugin has no iCloud sync
// (liked songs/collections are a local file), so they stay on the
// device — stated, not substituted.
//
// Adaptations, stated: Yingxia reads `Store.favorites`; here the
// liked set is `AlohaViewModel.favorites` and toggles go through
// the view model like song/collection likes. `Brand.rose` is the
// fixed favorites rose the home glyphs already use
// (`AlohaHomeView.favoritesRose`, Yingxia `App/GlassKit.swift:613`).
// `RouteLink` + `glassRow()` is a plain-button `NavigationLink`,
// as the other home/liked rows do it. The home link row itself is
// built in `AlohaHomeView` with the other link rows
// (`MusicLikedArtistsLink`, Yingxia `:31-51`: `music.mic` on a
// rose-gradient squircle, title, count, chevron). `MusicArtwork`
// (circular, `music.mic` placeholder) is an `AsyncImage` circle
// with the same placeholder symbol. `ContentText.display` has no
// counterpart in the plugin (script conversion of names is not
// ported), so the name shows as stored.

/// The favorites rose (Yingxia `Brand.rose`,
/// `App/GlassKit.swift:613`), fixed across themes — the same value
/// `AlohaHomeView.favoritesRose` uses for the home glyphs.
private let favoritesRose = Color(red: 0.95, green: 0.38, blue: 0.42)

/// Like or Unlike on an artist's page, beside Play and Shuffle
/// (Yingxia `MusicArtistLikeButton`,
/// `App/MusicLikedArtistsView.swift:8-28`).
struct MusicArtistLikeButton: View {
    @ObservedObject var viewModel: AlohaViewModel
    let name: String
    /// Their picture from the catalog, kept for Liked Artists.
    var artwork: URL?

    var body: some View {
        let on = viewModel.isLikedSync(artist: name)
        Button {
            Task { await viewModel.toggleLike(artist: MusicLikedArtist(name: name, artwork: artwork)) }
        } label: {
            Label(L.string(on ? "favorites.unlike" : "favorites.like"), systemImage: on ? "heart.fill" : "heart")
                .labelStyle(.iconOnly)
                .foregroundStyle(on ? AnyShapeStyle(favoritesRose) : AnyShapeStyle(.primary))
                .contentTransition(.symbolEffect(.replace))
        }
        .help(L.string(on ? "favorites.unlike" : "favorites.like"))
        .accessibilityLabel(on ? String(format: L.string("favorites.removeArtist"), name)
                               : String(format: L.string("favorites.addArtist"), name))
        .accessibilityIdentifier("music.artist.like")
    }
}

/// The artists liked from their pages, newest first. Each opens
/// their songs; Unlike from the row's heart or menu. (Yingxia
/// `MusicLikedArtistsView`, `App/MusicLikedArtistsView.swift:53-85`,
/// iOS branch: ScrollView + LazyVStack, spacing
/// `MusicLayout.rowSpacing` = 2, `pageContainer` padding, theme
/// canvas, player inset — as `LikedSongsView` lays out.)
struct MusicLikedArtistsView: View {
    @ObservedObject var viewModel: AlohaViewModel

    static var title: String { L.string("home.likedArtists") }

    var body: some View {
        let artists = viewModel.favorites.artists
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if artists.isEmpty {
                    emptyState(symbol: "music.mic", title: L.string("favorites.noArtists"),
                               message: L.string("favorites.noArtistsMessage"),
                               settings: viewModel.settingsStore.settings)
                }
                ForEach(artists) { MusicLikedArtistRow(artist: $0, viewModel: viewModel) }
            }
            // Yingxia `pageContainer` (`GlassKit.swift:735-740`):
            // 16pt on all sides, content capped at 1240pt wide.
            .padding(16)
            .frame(maxWidth: 1240)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ThemeBackdrop(settings: viewModel.settingsStore.settings) }
        .navigationTitle(Self.title)
        .navigationBarTitleDisplayMode(.inline)
        // Yingxia `musicPlayerInset`: this page carries its own
        // strip inset, as the other liked pages do.
        .alohaPlayerInset(player: viewModel.player, contentGap: 16)
        .task {
            await viewModel.reloadFavorites()
        }
    }
}

private struct MusicLikedArtistRow: View {
    let artist: MusicLikedArtist
    @ObservedObject var viewModel: AlohaViewModel

    var body: some View {
        HStack(spacing: 4) {
            link
            Button {
                Task { await viewModel.toggleLike(artist: artist) }
            } label: {
                Image(systemName: "heart.fill")
                    .font(.system(size: 17, weight: .medium)).foregroundStyle(favoritesRose)
                    .frame(width: 36, height: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(L.string("favorites.unlike"))
            .accessibilityLabel(String(format: L.string("favorites.removeArtist"), artist.name))
        }
    }

    private var link: some View {
        NavigationLink {
            MusicArtistView(name: artist.name, viewModel: viewModel)
        } label: {
            HStack(spacing: 14) {
                // Yingxia `MusicArtwork(url:size:symbol:cornerRadius:)`
                // at `MusicLayout.art` (48) with a circular crop
                // (`cornerRadius: art / 2`) and the `music.mic`
                // placeholder.
                if let artwork = artist.artwork {
                    AsyncImage(url: artwork) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.secondary.opacity(0.2)
                    }
                    .frame(width: 48, height: 48)
                    .clipShape(Circle())
                } else {
                    Image(systemName: "music.mic")
                        .frame(width: 48, height: 48)
                        .background(Color.secondary.opacity(0.2))
                        .clipShape(Circle())
                }
                Text(artist.name).font(.headline).lineLimit(1).foregroundStyle(.primary)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(role: .destructive) {
                Task { await viewModel.toggleLike(artist: artist) }
            } label: {
                Label(L.string("favorites.unlike"), systemImage: "heart.slash")
            }
        }
    }
}
