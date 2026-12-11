import Combine
import SwiftUI

// MARK: - The listener's own music (Yingxia `MusicOwnViews.swift`, 65b207d)
//
// The listener's own servers (Subsonic API) and local folders, as
// rows on the home page under Downloads and as sections in
// Settings. Kept here, not on the view model, since only Music
// uses it — Yingxia `MusicOwnViews.swift:1-6`.
//
// Aloha adaptations (every one noted where it lands):
// - Yingxia's `Store` / `MusicQueue(tracks:start:source:)` do not
//   exist here. Play goes through `PlayerViewModel.play(playlist:at:)`
//   with a synthetic `SavedPlaylist` (the collection/search pages'
//   pattern, `MusicCollectionView.playTracks(from:)` /
//   `MusicSearchView.playTracks(_:from:)`); the windowed queue is
//   `MusicOwnPlayButtons.queue(_:start:)` returning the window and
//   its adjusted start index.
// - Yingxia's `Favorites.musicToggled` static hook does not exist:
//   Aloha's likes live in `FavoritesStore` (an actor) behind
//   `AlohaViewModel.toggleLike` (`AlohaHomeView.swift:314-345`),
//   which this wave must not edit. `install(_:)` therefore takes
//   the view model and watches its published `favorites`: a
//   server-owned track entering or leaving Liked Songs stars or
//   unstars it on its server. The diff is seeded at install, so
//   the songs already liked then are not re-starred.
// - Yingxia's `MusicTrack` is Aloha's `PlaylistTrack`; its `ids`
//   are `catalogIDs` (`Models.swift:132`); a server ref is
//   `MusicServerRef.encode(server:id:)` in `catalogIDs[.server]`.
// - `L.string` keys are new for Wave 4 (see the Wave 3B report);
//   existing keys are reused wherever one already exists.
// - No Documents row: the plugin has no Documents folder of its
//   own (plan §7) — `showsLocal` only counts picked folders.

/// The listener's own music: servers, folders, and the local index
/// count. (Yingxia `MusicOwnModel`, `MusicOwnViews.swift:7-124`,
/// 65b207d.)
@MainActor @Observable final class MusicOwnModel {
    static let shared = MusicOwnModel()

    private(set) var servers: [MusicServer] = MusicServerLibrary.shared.servers
    private(set) var folders: [MusicLocalFolder] = MusicLocalLibrary.isAvailable ? MusicLocalLibrary.shared.folders : []
    private(set) var localSongs = 0
    /// While indexing: what was found and read so far.
    private(set) var scan: MusicLocalScanProgress?
    /// Bumped when the local index changed, so open pages read it again.
    private(set) var localRevision = 0
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var synced: Set<String> = []
    /// The server refs liked when the favorites were last read, for
    /// the install diff (see `install(_:)`).
    @ObservationIgnored private var likedServerRefs: Set<String> = []
    /// The view model whose favorites are watched, for stars and
    /// for `syncStars`. Weak: the module owns the view model.
    static weak var installedViewModel: AlohaViewModel?
    @ObservationIgnored private static var favoritesSink: AnyCancellable?

    private init() {
        observers.append(NotificationCenter.default.addObserver(forName: MusicServerLibrary.changed, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MusicOwnModel.shared.servers = MusicServerLibrary.shared.servers }
        })
        guard MusicLocalLibrary.isAvailable else { return }
        observers.append(NotificationCenter.default.addObserver(forName: MusicLocalLibrary.changed, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MusicOwnModel.shared.refreshLocal() }
        })
        Task { await refreshCount() }
    }

    /// Watches the view model's Liked Songs for server-owned
    /// tracks: liking or unliking one stars or unstars it on its
    /// server. (Yingxia `MusicOwnModel.install(_:)`,
    /// `MusicOwnViews.swift:32-37`, 65b207d — there the hook is
    /// `Favorites.musicToggled`; here the view model's published
    /// favorites are the hook, because `toggleLike` is the single
    /// path through `FavoritesStore.toggle(track:)` and this wave
    /// does not edit it.) Called at launch from
    /// `AlohaModule.makeRootView` / `moduleDidActivate`, mirroring
    /// Yingxia `Store.swift:398,526`. Safe to call again for the
    /// same view model.
    static func install(_ viewModel: AlohaViewModel) {
        guard installedViewModel !== viewModel else { return }
        installedViewModel = viewModel
        shared.likedServerRefs = Set(viewModel.favorites.tracks.compactMap { $0.catalogIDs?[.server] })
        favoritesSink = viewModel.$favorites
            .receive(on: DispatchQueue.main)
            .sink { _ in
                Task { @MainActor in MusicOwnModel.shared.applyFavoritesChange() }
            }
    }

    /// Stars or unstars the server songs whose liked state just
    /// changed. (Yingxia `Favorites.musicToggled`,
    /// `MusicOwnViews.swift:33-35`.)
    private func applyFavoritesChange() {
        guard let viewModel = Self.installedViewModel else { return }
        let current = Set(viewModel.favorites.tracks.compactMap { $0.catalogIDs?[.server] })
        for ref in current.subtracting(likedServerRefs) { MusicServerLibrary.shared.setStarred(ref, true) }
        for ref in likedServerRefs.subtracting(current) { MusicServerLibrary.shared.setStarred(ref, false) }
        likedServerRefs = current
    }

    private func refreshLocal() {
        folders = MusicLocalLibrary.shared.folders
        localRevision += 1
        Task { await refreshCount() }
    }

    private func refreshCount() async {
        localSongs = await Task.detached(priority: .utility) { MusicLocalLibrary.shared.songCount }.value
    }

    /// Whether the home page shows the local library's row.
    /// (Yingxia `MusicOwnViews.swift:52`, 65b207d — minus the
    /// Documents-folder clause: this plugin has no Documents
    /// folder, so only a picked folder counts.)
    var showsLocal: Bool { MusicLocalLibrary.isAvailable && (localSongs > 0 || !folders.isEmpty) }

    /// Indexes the folders: at once when asked, or when the last
    /// run was a while ago (a page opening). New and changed files
    /// only, so a run over an unchanged library is a walk through
    /// its folders. (Yingxia `MusicOwnViews.swift:56-66`, 65b207d;
    /// the 600s minimum interval is `MusicLocalLibrary.scan`'s
    /// `minimumInterval`.)
    func scanLocal(force: Bool = false) async {
        guard MusicLocalLibrary.isAvailable, scan == nil || force else { return }
        scan = MusicLocalScanProgress()
        await MusicLocalLibrary.shared.scan(minimumInterval: force ? 0 : 600) { progress in
            Task { @MainActor in if !progress.finished { MusicOwnModel.shared.scan = progress } }
        }
        scan = nil
        folders = MusicLocalLibrary.shared.folders
        await refreshCount()
    }

    func addFolder(_ url: URL) throws {
        let folder = try MusicLocalLibrary.shared.add(url)
        folders = MusicLocalLibrary.shared.folders
        Task {
            await MusicLocalLibrary.shared.scan([folder.id]) { progress in
                Task { @MainActor in MusicOwnModel.shared.scan = progress.finished ? nil : progress }
            }
            scan = nil
            await refreshCount()
        }
    }

    func removeFolder(_ id: String) {
        MusicLocalLibrary.shared.remove(id)
        folders = MusicLocalLibrary.shared.folders
    }

    /// Liked Songs and the server's starred songs as one, once a
    /// launch per server, when its page opens.
    /// (Yingxia `MusicOwnViews.swift:86-104`, 65b207d. Aloha has
    /// no `Favorites.setLiked(_:_:)` — the view model's
    /// `toggleLike(track:)` is the like/unlike path
    /// (`AlohaHomeView.swift:314-320`). The toggles below are
    /// therefore guarded by the current state, so they set
    /// absolutely as Yingxia's `favorites.setLiked(track, liked)`
    /// does (`Favorites.swift:297-306`, HEAD 1e1ac37): a plain
    /// toggle would flip the wrong way if the state changed
    /// between the plan and the apply. The re-star a guarded
    /// like triggers through the install diff is idempotent:
    /// the server already holds that state from the reconcile.)
    func syncStars(_ serverID: String) async {
        guard let viewModel = Self.installedViewModel, synced.insert(serverID).inserted else { return }
        let liked = viewModel.favorites.tracks.filter { $0.catalogIDs?[.server].flatMap(MusicServerRef.decode)?.server == serverID }
        do {
            let (like, unlike) = try await MusicServerLibrary.shared.syncStars(serverID, liked: liked)
            for track in like where !viewModel.isLikedSync(track: track) { await viewModel.toggleLike(track: track) }
            for track in liked where track.catalogIDs?[.server].map(unlike.contains) == true
                    && viewModel.isLikedSync(track: track) {
                await viewModel.toggleLike(track: track)
            }
        } catch {
            synced.remove(serverID)
            MusicDiagnostics.shared.record(.info, "music", "server stars not synced: \(error)")
        }
    }

    /// Why a song of the listener's own server or folder didn't
    /// play, in words. (Yingxia `MusicOwnViews.swift:107-123`,
    /// 65b207d, over Aloha's `SourceError` instead of Yingxia's
    /// `MusicProviderError`.)
    static func failure(_ error: SourceError, track: PlaylistTrack) -> String {
        if let ref = track.catalogIDs?[.server] {
            let name = MusicServerRef.decode(ref).flatMap { MusicServerLibrary.shared.server($0.server) }?.displayName
                ?? L.string("music.platform.server")
            switch error {
            case .authRequired: return String(format: L.string("own.serverAuthFailed"), name)
            case .noResource: return String(format: L.string("own.serverGone"), name)
            case .network, .timeout: return String(format: L.string("own.serverUnreachable"), name)
            default: return String(format: L.string("own.serverPlayFailed"), name)
            }
        }
        if error == .noResource { return L.string("own.fileGone") }
        return L.string("own.fileUnplayable")
    }
}

// MARK: - Home links

/// The indigo of a server row and the amber of the local row
/// (Yingxia `Brand.indigo` / `Brand.amber`, `MusicOwnViews.swift:153,163`;
/// Aloha's `ThemeRegions.standardDecor` holds the same icon
/// colours — `[1]` indigo, `[3]` amber, `ColorThemes.swift:247`).
enum MusicOwnTint {
    static let server = ThemeRegions.standardDecor[1]
    static let local = ThemeRegions.standardDecor[3]
}

/// A row on the home page, as Liked Songs' and Downloaded Songs'
/// are: a tinted tile, a title and a count. (Yingxia
/// `MusicOwnLinkLabel`, `MusicOwnViews.swift:127-148`, 65b207d —
/// the shape is Aloha's `homeLinkRow`, `AlohaHomeView.swift:1410+`,
/// 48pt tile, `.headline` title, `.subheadline` detail, chevron;
/// it is spelled out here because `homeLinkRow` is private to
/// `AlohaHomeView`.)
struct MusicOwnLinkLabel: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 48 * 0.42, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 48, height: 48)
                .background(tint.gradient, in: RoundedRectangle(cornerRadius: 48 * 0.3, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).lineLimit(1).foregroundStyle(.primary)
                Text(detail).font(.subheadline).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

/// The servers' and the local library's rows on the home page;
/// nothing until one is set up in Settings. (Yingxia
/// `MusicOwnLinks`, `MusicOwnViews.swift:148-176`, 65b207d;
/// `MusicView.swift:451`.)
struct MusicOwnLinks: View {
    let viewModel: AlohaViewModel

    var body: some View {
        let own = MusicOwnModel.shared
        ForEach(own.servers) { server in
            NavigationLink {
                MusicServerView(serverID: server.id, viewModel: viewModel)
            } label: {
                MusicOwnLinkLabel(symbol: "server.rack", tint: MusicOwnTint.server, title: server.displayName, detail: server.summary)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("music.server.\(server.id)")
            .padding(.bottom, 20)
        }
        if own.showsLocal {
            NavigationLink {
                MusicLocalView(viewModel: viewModel)
            } label: {
                MusicOwnLinkLabel(symbol: "folder.fill", tint: MusicOwnTint.local, title: L.string("music.platform.local"),
                                  detail: own.scan.map { String(format: L.string("own.indexing"), $0.found) }
                                    ?? String(format: L.string("home.tracksCount"), own.localSongs))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("music.local")
            .padding(.bottom, 20)
        }
    }
}

// MARK: - Chips, artist rows, play buttons

/// A chip row choosing what a library page lists. (Yingxia
/// `MusicOwnChips`, `MusicOwnViews.swift:179-196`, 65b207d — the
/// row is Aloha's `ScrollStrip` + `GlassGroup` + `GlassChipStyle`,
/// as the home's recent-search chips use them,
/// `AlohaHomeView.swift:1112-1126`.)
struct MusicOwnChips<Section: Hashable>: View {
    let sections: [Section]
    let name: (Section) -> String
    @Binding var selection: Section
    /// The theme's accent for the selected chip (1.0.125: the
    /// style's default is not the system accent any more, and
    /// Classic follows the theme like every other theme).
    let accent: Color

    var body: some View {
        ScrollStrip {
            GlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(sections, id: \.self) { section in
                        Button { selection = section } label: { Text(name(section)) }
                            .buttonStyle(GlassChipStyle(selected: selection == section, tint: accent))
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .padding(.bottom, 8)
    }
}

/// An artist row: their name and what they have. (Yingxia
/// `MusicOwnArtistRow`, `MusicOwnViews.swift:199-219`, 65b207d —
/// the cover is `MusicArtwork`, which asks `MusicOwnArtwork.data(for:)`
/// for the plugin's own `yingxia-music://` addresses; here that is
/// `CachedCoverImage`, which routes those addresses to
/// `MusicOwnArtwork.data(for:)` instead of `URLSession` — a plain
/// `AsyncImage` can never fetch the custom scheme, so server and
/// local artist covers rendered blank.)
struct MusicOwnArtistRow<Destination: View>: View {
    let name: String
    let detail: String
    var artwork: URL? = nil
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        NavigationLink(destination: destination) {
            HStack(spacing: 14) {
                if let artwork {
                    CachedCoverImage(url: artwork) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.secondary.opacity(0.2)
                    }
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                } else {
                    Image(systemName: "music.mic")
                        .frame(width: 48, height: 48)
                        .background(Color.secondary.opacity(0.2))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.headline).lineLimit(1).foregroundStyle(.primary)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// An album or playlist row on a server or local page. Aloha has
/// no shared `MusicCollectionRow` view — the search page spells
/// the row out (`MusicSearchView.collectionRow`,
/// `MusicSearchView.swift:1461-1500`, after Yingxia
/// `MusicCollectionRow`, `MusicView.swift:820`): 48pt art, title
/// `.headline`, subtitle · N songs · year · platform, chevron.
struct MusicOwnCollectionRow: View {
    let collection: MusicCollection

    var body: some View {
        HStack(spacing: 14) {
            if let cover = collection.artworkURL {
                // (Yingxia `MusicArtwork`, `MusicOwnViews.swift:199-219`, HEAD 1e1ac37 — the cover comes through
                // `MusicOwnArtwork.data(for:)` for the plugin's own `yingxia-music://` addresses; `CachedCoverImage`
                // routes those there, while a plain `AsyncImage` can never fetch the custom scheme, so server and
                // local album covers rendered blank.)
                CachedCoverImage(url: cover) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.secondary.opacity(0.2)
                }
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                Image(systemName: collection.kind == .album ? "square.stack" : "music.note.list")
                    .frame(width: 48, height: 48)
                    .background(Color.secondary.opacity(0.2))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(collection.title)
                    .font(.headline)
                    .lineLimit(1)
                Text(detailsText)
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

    /// Yingxia `MusicCollectionView.details`
    /// (`MusicView.swift:1022-1025`): subtitle · "%lld songs" ·
    /// year · platform, joined " · ".
    private var detailsText: String {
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
}

/// Play and Shuffle for a list of songs; a list longer than a
/// queue takes the songs around the one started. (Yingxia
/// `MusicOwnPlayButtons`, `MusicOwnViews.swift:222-249`, 65b207d.)
struct MusicOwnPlayButtons: View {
    let tracks: [PlaylistTrack]
    let source: String
    let player: PlayerViewModel

    var body: some View {
        HStack(spacing: 10) {
            Button {
                Self.play(tracks, start: 0, source: source, player: player)
            } label: {
                ControlButtonLabel(title: L.string("collection.play"), systemImage: "play.fill")
            }
            .buttonStyle(GlassButtonStyle(prominent: true, tint: player.themeAccent))
            .disabled(tracks.isEmpty)
            Button {
                Self.playShuffled(tracks, source: source, player: player)
            } label: {
                ControlButtonLabel(title: L.string("collection.shuffle"), systemImage: "shuffle")
            }
            .buttonStyle(GlassButtonStyle())
            .disabled(tracks.isEmpty)
        }
        .fixedSize()
    }

    /// At most `MusicCollections.trackLimit` songs, from a little
    /// before `start`, so a queue of a large library stays small
    /// to keep and to save. (Yingxia `MusicOwnPlayButtons.queue`,
    /// `MusicOwnViews.swift:240-249` — `trackLimit` is 500,
    /// `MusicCollections.swift:108`.)
    static func queue(_ tracks: [PlaylistTrack], start: Int) -> ([PlaylistTrack], Int) {
        let limit = MusicCollections.trackLimit
        guard tracks.count > limit else { return (tracks, start) }
        let lower = max(0, min(start - 50, tracks.count - limit))
        return (Array(tracks[lower..<min(tracks.count, lower + limit)]), start - lower)
    }

    /// Plays the windowed queue as an ephemeral list, never saved
    /// (the collection/search pages' `SavedPlaylist` pattern).
    static func play(_ tracks: [PlaylistTrack], start: Int, source: String, player: PlayerViewModel) {
        guard !tracks.isEmpty else { return }
        let (window, index) = queue(tracks, start: start)
        let playlist = SavedPlaylist(
            playlistId: "own-\(UUID().uuidString)", title: source, sourceInput: "",
            isComplete: true, tracks: window, source: window.first?.source)
        player.play(playlist: playlist, at: index)
    }

    /// Shuffles the list (at most `trackLimit` songs) with a random
    /// first track, as `playShuffled` does (1.0.42).
    static func playShuffled(_ tracks: [PlaylistTrack], source: String, player: PlayerViewModel) {
        guard !tracks.isEmpty else { return }
        let shuffled = Array(tracks.shuffled().prefix(MusicCollections.trackLimit))
        let playlist = SavedPlaylist(
            playlistId: "own-\(UUID().uuidString)", title: source, sourceInput: "",
            isComplete: true, tracks: shuffled, source: shuffled.first?.source)
        player.playShuffled(playlist: playlist)
    }
}

// MARK: - Search field

/// A search field on a library page. (Yingxia
/// `MusicOwnSearchField` / `musicOwnSearch`,
/// `MusicOwnViews.swift:252-277`, 65b207d — iOS pins a glass
/// field, as Liked Songs does; in Aloha that field is the shared
/// `PushedSearchField`, `MusicSearchView.swift:1959`.)
struct MusicOwnSearchField: ViewModifier {
    @Binding var text: String
    let prompt: String

    func body(content: Content) -> some View {
        content.modifier(PushedSearchField(query: $text, prompt: prompt))
    }
}

extension View {
    /// The pinned glass search field of a library page (Yingxia
    /// `musicOwnSearch`, `MusicOwnViews.swift:267-277`).
    func musicOwnSearch(text: Binding<String>, prompt: String) -> some View {
        modifier(MusicOwnSearchField(text: text, prompt: prompt))
    }
}

// MARK: - Go to Artist

/// Go to Artist for a song of the listener's own server or folder:
/// the artist there, not in the catalogs. (Yingxia
/// `MusicOwnArtistPage`, `MusicOwnViews.swift:280-288`, 65b207d.)
enum MusicOwnArtistPage {
    @MainActor static func view(for track: PlaylistTrack, artist: String, viewModel: AlohaViewModel) -> AnyView? {
        if let ref = track.catalogIDs?[.server], let server = MusicServerRef.decode(ref)?.server {
            return AnyView(MusicServerArtistView(serverID: server, artistID: nil, name: artist, viewModel: viewModel))
        }
        if track.catalogIDs?[.local] != nil {
            return AnyView(MusicLocalArtistView(name: artist, viewModel: viewModel))
        }
        return nil
    }
}

/// Where a song's "Go to Artist" goes, as a navigation destination: the artist's page on their own server or in
/// their own folders (Yingxia `MusicOwnArtistPage.view` above). The page holds one in state and pushes it with
/// `.navigationDestination(item:)`.
struct MusicOwnArtistPageDestination: Identifiable, Hashable {
    let id = UUID()
    let page: AnyView

    static func == (lhs: MusicOwnArtistPageDestination, rhs: MusicOwnArtistPageDestination) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

/// The song-row menu on the listener's own pages — Yingxia
/// `MusicTrackRow`'s menu (`App/MusicView.swift:636-668`, HEAD
/// 1e1ac37), in Yingxia's order: Like, Play Next, Add to Up Next,
/// Add to Playlist, Go to Artist, Go to Album, Play MV, Divider,
/// Download. "Go to Artist" routes through
/// `MusicOwnArtistPage.view`, so a song of the listener's own
/// server or folder opens the artist there, not in the catalogs;
/// a song with no own artist (a catalog song listed here) shows
/// no such item. "Go to Album" shows when the song's album page
/// is known (`MusicAlbumLookup.known`, which carries own albums).
/// Play MV plays the row first when it is not the current track,
/// as the search page's menu does
/// (`MusicSearchView.swift:1309-1321`).
struct MusicOwnTrackMenu: View {
    let track: PlaylistTrack
    /// The list's songs, in order, for playing the row.
    let tracks: [PlaylistTrack]
    let index: Int
    let viewModel: AlohaViewModel
    /// Plays this row in its list.
    let play: () -> Void
    /// Pushes the artist's own page (the caller holds the destination state).
    let goToArtist: (PlaylistTrack, String) -> Void

    var body: some View {
        Button {
            Task { await viewModel.toggleLike(track: track) }
        } label: {
            Label(
                L.string(viewModel.isLikedSync(track: track) ? "favorites.unlike" : "favorites.like"),
                systemImage: viewModel.isLikedSync(track: track) ? "heart.slash" : "heart")
        }
        Button { viewModel.player.playNext(track: track) } label: {
            Label(L.string("search.playNext"), systemImage: "text.line.first.and.arrowtriangle.forward")
        }
        Button { viewModel.player.enqueue(track: track) } label: {
            Label(L.string("search.enqueue"), systemImage: "text.line.last.and.arrowtriangle.forward")
        }
        MusicPlaylistMenu(tracks: [track], viewModel: viewModel)
        if let artist = track.artist, !artist.isEmpty,
           MusicOwnArtistPage.view(for: track, artist: artist, viewModel: viewModel) != nil {
            Button { goToArtist(track, artist) } label: {
                Label(L.string("artist.viewArtist"), systemImage: "music.mic")
            }
        }
        if MusicAlbumLookup.known(track) != nil {
            Button { Task { await viewModel.openAlbum(for: track) } } label: {
                Label(L.string("collection.viewAlbum"), systemImage: "square.stack")
            }
        }
        Button { playMusicVideo() } label: {
            Label(L.string("search.playMV"), systemImage: "music.note.tv")
        }
        Divider()
        Button { Task { await viewModel.player.download(track: track) } } label: {
            Label(L.string("search.download"), systemImage: "arrow.down.to.line")
        }
    }

    /// Play a row's MV: the player only plays the MV of the current track, so a non-playing row starts playing
    /// first and its MV opens once the track is current.
    private func playMusicVideo() {
        if viewModel.player.currentTrack?.videoId == track.videoId {
            viewModel.player.openMusicVideo()
            return
        }
        play()
        Task {
            try? await Task.sleep(for: .milliseconds(800))
            if viewModel.player.currentTrack?.videoId == track.videoId {
                viewModel.player.openMusicVideo()
            }
        }
    }
}
