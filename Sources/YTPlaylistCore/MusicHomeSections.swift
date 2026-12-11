import Foundation

// MARK: - Home sections (Yingxia `MusicHome`, UI spec §1)
//
// The music home page's section order, as pure model logic: the
// home view renders whatever this returns, in this order. A section
// appears only when it has something to show — except `.downloads`,
// which always renders (1.0.83, audit item 11; see below).
//
// Order (UI spec §1, downloads moved 1.0.110 — see below):
//   resume → likedSongs → likedCollections → likedArtists
//   → downloads → playlists → own → browse → history
// Empty state: when Yingxia's `empty` holds (see `sections()` —
// no resume point, no history, downloads library empty, browse
// settled with no shelves, no playlists, no own servers or local
// library), the home shows the empty state (`.empty`: "search for
// a song") after the always-visible downloads link.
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
    /// "Liked Artists" link (1.0.107, Yingxia #5389:
    /// `App/MusicView.swift:462-463`, after liked collections,
    /// before playlists).
    case likedArtists
    /// Downloads entry (1.0.83: always shown, so the empty
    /// cached-songs page stays reachable). (1.0.110) Above
    /// "My playlists": Jack's order (2026-12-10 23:14 HST,
    /// device screenshot) — Yingxia puts downloads after
    /// playlists (`App/MusicView.swift:466-467`, HEAD 903fe33),
    /// Jack wants cached songs first.
    case downloads
    /// "My playlists" link.
    case playlists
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
    /// `browseLoaded` renders the `.browse` section — the home
    /// passes true always, because the shelves view owns its own
    /// loading / failure UI, so the section is rendered and the
    /// shelves decide what to show. It is NOT the empty decision's
    /// browse input: that is `browseHasShelves` + `browseLoading`
    /// (Yingxia `App/MusicView.swift:437` — the page is empty only
    /// once browse has settled with no shelves).
    public static func sections(
        hasResume: Bool,
        likedSongCount: Int,
        likedCollectionCount: Int,
        likedArtistCount: Int = 0,
        playlistCount: Int,
        historyCount: Int,
        browseLoaded: Bool,
        hasOwnServers: Bool = false,
        showsLocal: Bool = false,
        /// Whether the downloads library holds anything — Yingxia's
        /// `empty` counts the *library* (`App/MusicView.swift:434,
        /// 437`: `downloads = !MusicDownloadLibrary.shared.items.isEmpty`),
        /// not the link: the link always renders (see the header
        /// comment) but a non-empty library still means the page is
        /// not empty.
        hasDownloads: Bool = false,
        /// Whether browse actually has shelves to show
        /// (`!browse.sections.isEmpty`).
        browseHasShelves: Bool = false,
        /// Whether a browse load is in flight — Yingxia's `empty`
        /// also requires `!browse.loading` (`App/MusicView.swift:437`):
        /// while the shelves are still loading the spinner shows,
        /// not the empty state.
        browseLoading: Bool = false
    ) -> [HomeSection] {
        var sections: [HomeSection] = []
        if hasResume { sections.append(.resume) }
        if likedSongCount > 0 { sections.append(.likedSongs) }
        if likedCollectionCount > 0 { sections.append(.likedCollections) }
        if likedArtistCount > 0 { sections.append(.likedArtists) }
        // (1.0.83) Always present — see the header comment. The
        // `.empty` decision below ignores it: the link is not the
        // library, and the link stays in the list either way.
        // (1.0.110) Before playlists, per Jack (see the case
        // comment above).
        sections.append(.downloads)
        if playlistCount > 0 { sections.append(.playlists) }
        // (1.0.93) The listener's own servers and folders, after
        // downloads and before browse (Yingxia
        // `MusicView.swift:451`, 65b207d) — nothing until one is
        // set up in Settings.
        if hasOwnServers || showsLocal { sections.append(.own) }
        if browseLoaded { sections.append(.browse) }
        if historyCount > 0 { sections.append(.history) }
        // (1.0.98 G5) The empty state, decided exactly how Yingxia
        // decides it (`App/MusicView.swift:437`, HEAD 1e1ac37):
        // history empty, no resume point, downloads library empty,
        // browse settled with no shelves, no playlists, no own
        // servers or local library. It is appended at the end, in
        // the history block's slot — Yingxia's EmptyPage sits in
        // the `else if empty` after the history list (`:519-524`).
        // Liked songs and collections are NOT part of Yingxia's
        // formula — their links render above (`:457-461`) and the
        // empty page still follows when everything in the formula
        // is absent — so they do not suppress it here either.
        // Before this, `.empty` could never return: `.downloads`
        // is unconditional, so the old `sections.isEmpty` fallback
        // below it was always false.
        let empty = !hasResume && historyCount == 0 && !hasDownloads
            && !browseHasShelves && !browseLoading && playlistCount == 0
            && !hasOwnServers && !showsLocal
        if empty { sections.append(.empty) }
        return sections
    }
}
