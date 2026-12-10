import SwiftUI

// MARK: - Song picker (several songs at once, shared)
//
// One list's Select puts its rows in an edit mode, where a tap picks a song, and a bar acts
// on all of them: add them to a playlist or move them to another, Up Next, Like, Remove
// (Yingxia `MusicSongPicker`, `App/MusicSongPicker.swift:9-42`, HEAD 1e1ac37). Moved here
// from the cached page (1.0.93, `MusicDownloadsView.swift`) in 1.0.98 so the search page —
// and later the playlist/collection/own pages — share the one mechanism instead of each
// growing its own local picker type. Behaviour on the cached page is unchanged: it
// constructs `.downloads` and passes its store, exactly as before.

/// The songs picked on one list, and what the list is, which decides what Remove means —
/// Yingxia `MusicSongPicker` (`App/MusicSongPicker.swift:9-42`, HEAD 1e1ac37), with
/// `PlaylistTrack` in place of Yingxia's `MusicTrack` (its `id` is the track id, as
/// `PlaylistTrack.id` is the `videoId`). The cached page constructs `.downloads`, the
/// search page `.list`; the other cases are Yingxia's enum, kept whole for the playlist
/// and liked pages that reuse this file next.
@MainActor @Observable final class MusicSongPicker {
    enum Context: Equatable {
        /// One of the listener's playlists: Remove takes songs out of it, and they can move to another.
        case playlist(String)
        /// Liked Songs: Remove unlikes them.
        case liked
        /// Cached Songs: Remove deletes the saved copies.
        case downloads
        /// Search results, an album, a catalog's playlist or chart, an artist's songs: nothing to remove.
        case list
    }

    let context: Context
    private(set) var active = false
    private(set) var ids: Set<String> = []

    init(_ context: Context) { self.context = context }

    func begin() { ids = []; active = true }
    func end() { active = false; ids = [] }
    func toggle(_ track: PlaylistTrack) { if ids.contains(track.videoId) { ids.remove(track.videoId) } else { ids.insert(track.videoId) } }
    func contains(_ track: PlaylistTrack) -> Bool { ids.contains(track.videoId) }
    func selectAll(_ tracks: [PlaylistTrack]) { ids = Set(tracks.map(\.videoId)) }
    /// The picked songs in the list's order, once each.
    func picked(_ tracks: [PlaylistTrack]) -> [PlaylistTrack] {
        var seen = Set<String>()
        return tracks.filter { ids.contains($0.videoId) && seen.insert($0.videoId).inserted }
    }
    /// Songs picked that left the list (removed elsewhere) no longer count.
    func keep(_ tracks: [PlaylistTrack]) {
        let present = Set(tracks.map(\.videoId))
        if !ids.isSubset(of: present) { ids.formIntersection(present) }
    }
}

/// "Select" in a list's header: starts its edit mode — Yingxia `MusicSelectButton`
/// (`App/MusicSongPicker.swift:45-54`, HEAD 1e1ac37).
struct MusicSelectButton: View {
    let picker: MusicSongPicker

    var body: some View {
        Button { withAnimation(.smooth(duration: 0.2)) { picker.begin() } } label: {
            Label(L.string("picker.select"), systemImage: "checkmark.circle")
        }
        .accessibilityIdentifier("music.select")
    }
}

/// The round check in front of a row in edit mode — Yingxia `MusicPickMark`
/// (`App/MusicSongPicker.swift:56-66`, HEAD 1e1ac37). 22pt on iOS (`MusicLayout.pickMark`,
/// `App/MusicView.swift:421`). The accent is passed in: Yingxia uses `Brand.accent`; Aloha's
/// accent is the theme accent.
struct MusicPickMark: View {
    let on: Bool
    let accent: Color

    var body: some View {
        Image(systemName: on ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 22, weight: .regular))
            .foregroundStyle(on ? AnyShapeStyle(accent) : AnyShapeStyle(.tertiary))
            .contentTransition(.symbolEffect(.replace))
            .accessibilityHidden(true)
    }
}

/// What can be done with the picked songs, as buttons and menus: the bar's actions — Yingxia
/// `MusicPickerActions` (`App/MusicSongPicker.swift:68-147`, HEAD 1e1ac37). `viewModel`/
/// `player` are passed in — Yingxia reads its `Store` from the environment; this plugin
/// passes its objects explicitly, as every view here does. `downloadsStore` is only needed
/// for the `.downloads` context (the cached page passes it; other pages leave it nil).
/// In a playlist the bar has both menus (Yingxia `:80-86`): Add to Playlist, with the
/// list on screen left out, and Move to Playlist, which takes the picked songs out of
/// it for the list chosen.
struct MusicPickerActions: View {
    let picker: MusicSongPicker
    /// The list's songs in its order.
    let tracks: [PlaylistTrack]
    let viewModel: AlohaViewModel
    let player: PlayerViewModel
    var downloadsStore: DownloadsStore? = nil

    var body: some View {
        let picked = picker.picked(tracks)
        let none = picked.isEmpty
        let playlist: String? = if case .playlist(let id) = picker.context { id } else { nil }
        Group {
            MusicPlaylistMenu(tracks: picked, viewModel: viewModel, excluding: playlist, done: { picker.end() })
                .disabled(none)
            if let playlist {
                MusicPlaylistMenu(tracks: picked, viewModel: viewModel, moving: playlist, done: { picker.end() })
                    .disabled(none)
            }
            Button { player.enqueue(tracks: picked); picker.end() } label: {
                Label(L.string("search.enqueue"), systemImage: "text.line.last.and.arrowtriangle.forward")
            }
            .disabled(none)
            // In a playlist the bar has Move and Remove too, so Like waits in More: five fit
            // across a phone (Yingxia `:107-108`).
            if picker.context != .liked, playlist == nil { like(picked) }
            remove(picked)
            Menu {
                if playlist != nil { like(picked) }
                Button { player.playNext(tracks: picked); picker.end() } label: {
                    Label(L.string("search.playNext"), systemImage: "text.line.first.and.arrowtriangle.forward")
                }
                // (Yingxia `:120`) The download items are skipped for the downloads context:
                // these songs are already saved. Aloha has no `MusicDownloadMenuItems`
                // component, so the picked songs are cached through the same single-track
                // download the row menu uses (`search.download`).
                if picker.context != .downloads {
                    Button {
                        Task {
                            for track in picked { await player.download(track: track) }
                        }
                        picker.end()
                    } label: {
                        Label(L.string("search.download"), systemImage: "arrow.down.to.line")
                    }
                }
            } label: {
                Label(L.string("player.more"), systemImage: "ellipsis.circle")
            }
            .disabled(none)
        }
    }

    /// Like for the picked songs, or Unlike when every one of them is liked already
    /// (Yingxia `:124-135`).
    private func like(_ picked: [PlaylistTrack]) -> some View {
        let allLiked = !picked.isEmpty && picked.allSatisfy { viewModel.isLikedSync(track: $0) }
        return Button {
            Task {
                if allLiked {
                    for track in picked { await viewModel.toggleLike(track: track) }
                } else {
                    // Yingxia likes every picked song; a toggle would unlike the ones already
                    // liked, so only the unliked ones are toggled.
                    for track in picked where !viewModel.isLikedSync(track: track) {
                        await viewModel.toggleLike(track: track)
                    }
                }
                picker.end()
            }
        } label: {
            Label(L.string(allLiked ? "favorites.unlike" : "favorites.like"), systemImage: allLiked ? "heart.slash" : "heart")
        }
        .disabled(picked.isEmpty)
    }

    /// Remove for the picked songs, by what the list is (Yingxia `:138-147`): out of the
    /// playlist, unliked, the saved copies deleted, or — for a plain list like the search
    /// results — nothing to remove. The delete menu asks once more: deleting saved copies
    /// can't be undone. Not a dialog: one on a pushed page hangs tvOS 27 (Yingxia `:140-141`).
    @ViewBuilder private func remove(_ picked: [PlaylistTrack]) -> some View {
        switch picker.context {
        case .playlist(let id):
            Button(role: .destructive) {
                Task {
                    // The list is re-read before each removal: `removeTrack` saves a fresh
                    // copy of the list it was handed, so handing every call the same stale
                    // snapshot would keep only the last removal.
                    for track in picked {
                        guard let list = viewModel.playlists.first(where: { $0.playlistId == id }) else { break }
                        await viewModel.removeTrack(track, from: list)
                    }
                    picker.end()
                }
            } label: {
                Label(L.string("tracklist.removeFromPlaylist"), systemImage: "minus.circle")
            }
            .disabled(picked.isEmpty)
        case .liked:
            Button(role: .destructive) {
                Task {
                    for track in picked where viewModel.isLikedSync(track: track) {
                        await viewModel.toggleLike(track: track)
                    }
                    picker.end()
                }
            } label: {
                Label(L.string("favorites.unlike"), systemImage: "heart.slash")
            }
            .disabled(picked.isEmpty)
        case .downloads:
            Menu {
                Button(role: .destructive) {
                    guard let downloadsStore else { picker.end(); return }
                    let ids = picked.map(\.videoId)
                    player.downloadQueue?.remove(ids)
                    for id in ids {
                        if let saved = downloadsStore.tracks.first(where: { $0.id == id }) {
                            try? downloadsStore.delete(saved)
                        }
                    }
                    picker.end()
                } label: {
                    Label(picked.count == 1 ? L.string("picker.deleteSong") : String(format: L.string("picker.deleteSongs"), picked.count), systemImage: "trash")
                }
            } label: { Label(L.string("home.delete"), systemImage: "trash") }
            .disabled(picked.isEmpty)
        case .list:
            EmptyView()
        }
    }
}

/// The bar a list shows in edit mode: how many are picked, Select All, Done, and the actions.
/// Along the bottom on iPhone and iPad — Yingxia `MusicPickerBar`
/// (`App/MusicSongPicker.swift:150-213`, HEAD 1e1ac37), iOS branch only: the tvOS branch (bar
/// at the head of the list) and the macOS branch (bar at the top) are not ported — this plugin
/// builds for iOS only. 16pt horizontal padding is `Layout.gutter` on iOS (Yingxia
/// `GlassKit.swift:627`); 560pt is Yingxia's cap.
struct MusicPickerBar: View {
    let picker: MusicSongPicker
    let tracks: [PlaylistTrack]
    let viewModel: AlohaViewModel
    let player: PlayerViewModel
    var downloadsStore: DownloadsStore? = nil

    var body: some View {
        let count = picker.picked(tracks).count
        let all = count == Set(tracks.map(\.id)).count && count > 0
        VStack(spacing: 6) {
            HStack(spacing: 12) {
                Button { all ? picker.selectAll([]) : picker.selectAll(tracks) } label: { Text(L.string(all ? "picker.deselectAll" : "picker.selectAll")) }
                    .buttonStyle(.plain)
                Spacer(minLength: 8)
                Text(String(format: L.string("picker.selected"), count)).font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(1)
                Spacer(minLength: 8)
                Button { withAnimation(.smooth(duration: 0.2)) { picker.end() } } label: { Text(L.string("videoplayer.done")).fontWeight(.semibold) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("music.select.done")
            }
            .font(.subheadline)
            .frame(height: 30)
            HStack(spacing: 0) {
                MusicPickerActions(picker: picker, tracks: tracks, viewModel: viewModel, player: player, downloadsStore: downloadsStore)
                    .labelStyle(MusicPickerLabelStyle())
                    .buttonStyle(.plain)
                    .menuStyle(.button)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .glassSurface(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .frame(maxWidth: 560)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// An action in the bar: its symbol over a short name, each taking an equal share of the width —
/// Yingxia `MusicPickerLabelStyle` (`App/MusicSongPicker.swift:217-231`, HEAD 1e1ac37), iOS only.
private struct MusicPickerLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 3) {
            configuration.icon.font(.system(size: 17, weight: .medium)).frame(height: 22)
            configuration.title.font(.caption2).lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.85)
                .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(.rect)
    }
}

extension View {
    /// The edit mode's bar, while `picker` is active: pinned to the bottom of the page on iPhone
    /// and iPad — Yingxia `.musicPickerBar` (`App/MusicSongPicker.swift:234-268`, HEAD 1e1ac37),
    /// iOS branch only (the macOS top-bar and tvOS no-op branches are not ported — this plugin
    /// builds for iOS only). `viewModel`/`player` are passed in: Yingxia reads its `Store`
    /// from the environment; this plugin passes its objects explicitly. `downloadsStore` is
    /// only needed for the `.downloads` context.
    @ViewBuilder func musicPickerBar(_ picker: MusicSongPicker, tracks: [PlaylistTrack], viewModel: AlohaViewModel, player: PlayerViewModel, downloadsStore: DownloadsStore? = nil) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            if picker.active { MusicPickerBar(picker: picker, tracks: tracks, viewModel: viewModel, player: player, downloadsStore: downloadsStore) }
        }
        .onChange(of: tracks.map(\.id)) { picker.keep(tracks) }
    }
}
