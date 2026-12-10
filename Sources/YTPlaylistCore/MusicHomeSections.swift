import Foundation

// MARK: - Home sections (Yingxia `MusicHome`, UI spec §1)
//
// The music home page's section order, as pure model logic: the
// home view renders whatever this returns, in this order. A section
// appears only when it has something to show — except `.downloads`,
// which always renders (1.0.83, audit item 11; see below).
//
// Order (UI spec §1):
//   resume → likedSongs → likedCollections → playlists → downloads
//   → own → browse → history
// Empty state: when resume / liked / playlists / history are all
// empty and browse has loaded nothing, the home shows only the
// empty state (`.empty`: "search for a song").
//
// Why `.downloads` is unconditional — and where Yingxia differs:
// Yingxia's own Music page gates the link on a non-empty library
// (`App/MusicView.swift:356`: `let downloads =
// !MusicDownloadLibrary.shared.items.isEmpty`; `:381`: `if
// downloads { MusicDownloadsLink()... }`). But Yingxia's
// always-visible route to the (possibly empty) cached-songs page
// is its app-level Downloads tab, which sits in the tab bar and
// the sidebar (`App/MoreView.swift:35, 37` — `.downloads` in both
// lists) and opens `DownloadsView`, whose Music kind embeds the
// cached-songs page (`App/DownloadsView.swift:161-162`) or shows
// the empty-downloads message when the library is empty
// (`:167-170`). Aloha is a plugin with no app-level tab, so the
// home link is its only entry: hiding it when empty made the
// empty cached-songs page unreachable. Per Jack's audit item 11
// (2026-12-09 09:46 HST: do all of it per upstream, one version
// per item), the home link always shows. The link component itself
// has no internal gating (`App/MusicDownloadsView.swift:442-483`),
// and its subtitle is already exact for the empty case:
// `details` always starts with `"%lld songs"` (`:474-475`), so
// zero songs reads "0 songs", with the total size appended only
// when it is non-zero (`:478`) — which is what
// `AlohaHomeView.downloadsSubtitle` already does.

public enum HomeSection: Equatable, Sendable {
    /// "Continue playing" card (a saved resume point exists).
    case resume
    /// "Liked songs" link.
    case likedSongs
    /// "Liked albums and playlists" link.
    case likedCollections
    /// "My playlists" link.
    case playlists
    /// Downloads entry (1.0.83: always shown, so the empty
    /// cached-songs page stays reachable).
    case downloads
    /// The listener's own servers and folders (1.0.93, Yingxia
    /// `MusicOwnLinks`, `MusicOwnViews.swift:148-176` at 65b207d):
    /// one row per server plus the local row, only once set up
    /// in Settings — gated on servers existing or `showsLocal`
    /// (`MusicView.swift:451`).
    case own
    /// Browse shelves (charts / recommended playlists / new albums).
    case browse
    /// "Recently played" list.
    case history
    /// Nothing to show: the empty state.
    case empty
}

public enum MusicHomeSections {
    /// The home sections for the given state, in display order.
    /// `browseLoaded` is true once the browse shelves have loaded
    /// at least one shelf's content (a failed/empty load is not
    /// loaded content, and does not by itself keep the page
    /// non-empty).
    public static func sections(
        hasResume: Bool,
        likedSongCount: Int,
        likedCollectionCount: Int,
        playlistCount: Int,
        historyCount: Int,
        browseLoaded: Bool,
        hasOwnServers: Bool = false,
        showsLocal: Bool = false
    ) -> [HomeSection] {
        var sections: [HomeSection] = []
        if hasResume { sections.append(.resume) }
        if likedSongCount > 0 { sections.append(.likedSongs) }
        if likedCollectionCount > 0 { sections.append(.likedCollections) }
        if playlistCount > 0 { sections.append(.playlists) }
        // (1.0.83) Always present — see the header comment. The
        // `.empty` fallback below is therefore unreachable while
        // `.downloads` is unconditional; it stays as a safety net
        // so the home never renders an empty section list.
        sections.append(.downloads)
        // (1.0.93) The listener's own servers and folders, after
        // downloads and before browse (Yingxia
        // `MusicView.swift:451`, 65b207d) — nothing until one is
        // set up in Settings.
        if hasOwnServers || showsLocal { sections.append(.own) }
        if browseLoaded { sections.append(.browse) }
        if historyCount > 0 { sections.append(.history) }
        if sections.isEmpty { return [.empty] }
        return sections
    }
}
