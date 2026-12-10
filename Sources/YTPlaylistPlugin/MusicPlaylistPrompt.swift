import SwiftUI

// MARK: - Playlist name prompt (1.0.99)
//
// The name a new playlist — or a renamed one — is asked for here,
// once, at the root of the window, instead of creating the list
// at once without asking (G5, Yingxia `MusicPlaylistPrompt` +
// `MusicPlaylistPromptHost`, `App/MusicPlaylistViews.swift:78-142`,
// HEAD 1e1ac37).
//
// Yingxia asks with an alert: the title is "New Playlist" for a
// new list ("Rename" for a rename), the field reads "Playlist
// Name", the buttons are Create/Rename and Cancel. A blank name
// falls back to "Untitled Playlist" (numbered when taken, G12).
// When the list is a move, the songs are taken out of the source
// list after the new one is made (`MusicPlaylistViews.swift:107-108`).

/// The name to ask for: a new list holding these songs (taken out
/// of `moveFrom` when given), or a new name for the list with this id.
struct MusicPlaylistPrompt: Identifiable {
    enum Kind {
        /// A new list holding these songs; when `moveFrom` is given,
        /// the songs are taken out of that list once the new one exists.
        case create([PlaylistTrack], moveFrom: String?)
        /// A new name for the list with this id.
        case rename(String)
    }

    let id = UUID()
    let kind: Kind

    init(_ kind: Kind) { self.kind = kind }
}

extension View {
    /// Show the playlist name prompt on this view. Mounted on the
    /// module root (see `AlohaRootView`): every path that asks for
    /// a name — the "Add to Playlist" menu, the sheet, the My
    /// Playlists button — is presented from the root, so the root
    /// host answers it. Yingxia mounts a second host on its Now
    /// Playing screen (`MusicNowPlayingScreen.swift:339`), because
    /// its player covers the root's prompt; Aloha does not, and
    /// that is a stated gap, not an oversight: `NowPlayingView`
    /// only ever receives the player, never the view model, and
    /// threading it through the presenter was not done in this
    /// version. If the sheet that asks from Now Playing ever
    /// shows over the player, the prompt behind it is the next
    /// thing to fix.
    func musicPlaylistPrompts(viewModel: AlohaViewModel) -> some View {
        modifier(MusicPlaylistPromptHost(viewModel: viewModel))
    }
}

/// The host: the alert, and the commit when the reader answers.
/// The typed name is kept in `@State` and reset whenever a new
/// prompt arrives — for a rename it starts from the list's
/// current name, for a new list it starts empty (Yingxia
/// `MusicPlaylistPromptHost`, `MusicPlaylistViews.swift:90-142`).
private struct MusicPlaylistPromptHost: ViewModifier {
    @ObservedObject var viewModel: AlohaViewModel
    @State private var name = ""

    func body(content: Content) -> some View {
        let prompt = viewModel.playlistPrompt
        let renaming: Bool
        if case .rename = prompt?.kind { renaming = true } else { renaming = false }
        content
            .alert(
                L.string(renaming ? "home.renameTitle" : "playlist.newPlaylistTitle"),
                isPresented: Binding(
                    get: { prompt != nil },
                    set: { if !$0 { viewModel.playlistPrompt = nil } }
                )
            ) {
                TextField(L.string("search.playlistTitle"), text: $name)
                Button(L.string(renaming ? "home.rename" : "playlist.create")) {
                    guard let prompt = viewModel.playlistPrompt else { return }
                    switch prompt.kind {
                    case .create(let tracks, let source):
                        Task {
                            // The new list is made first; the songs
                            // are then taken out of the source list,
                            // one at a time, each against the list as
                            // it stands after the last removal (see
                            // `MusicPickerActions` remove, which does
                            // the same).
                            if await viewModel.createPlaylist(
                                name: name,
                                fallback: L.string("playlist.untitled"),
                                tracks: tracks
                            ) != nil, let source {
                                for track in tracks {
                                    if let playlist = viewModel.playlists.first(where: { $0.playlistId == source }) {
                                        await viewModel.removeTrack(track, from: playlist)
                                    }
                                }
                            }
                        }
                    case .rename(let id):
                        if let playlist = viewModel.playlists.first(where: { $0.playlistId == id }) {
                            viewModel.rename(playlist, to: name)
                        }
                    }
                }
                Button(L.string("home.renameCancel"), role: .cancel) {}
            }
            .onChange(of: prompt?.id, initial: true) {
                guard let prompt else { return }
                if case .rename(let id) = prompt.kind {
                    name = viewModel.playlists.first(where: { $0.playlistId == id })?.displayTitle ?? ""
                } else {
                    name = ""
                }
            }
    }
}
