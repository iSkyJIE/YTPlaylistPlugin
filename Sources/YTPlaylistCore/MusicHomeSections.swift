import Foundation

// MARK: - Home sections (Yingxia `MusicHome`, UI spec §1)
//
// The music home page's section order, as pure model logic: the
// home view renders whatever this returns, in this order. A section
// appears only when it has something to show — a link with a zero
// count is not a section, which is what makes the empty state
// reachable (see below).
//
// Order (UI spec §1):
//   resume → likedSongs → likedCollections → playlists → downloads
//   → browse → history
// Empty state: when resume / liked / playlists / downloads /
// history are all empty and browse has loaded nothing, the home
// shows only the empty state (`.empty`: "search for a song").

public enum HomeSection: Equatable, Sendable {
    /// "Continue playing" card (a saved resume point exists).
    case resume
    /// "Liked songs" link.
    case likedSongs
    /// "Liked albums and playlists" link.
    case likedCollections
    /// "My playlists" link.
    case playlists
    /// Downloads entry (only when songs are downloaded).
    case downloads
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
        hasDownloads: Bool,
        historyCount: Int,
        browseLoaded: Bool
    ) -> [HomeSection] {
        var sections: [HomeSection] = []
        if hasResume { sections.append(.resume) }
        if likedSongCount > 0 { sections.append(.likedSongs) }
        if likedCollectionCount > 0 { sections.append(.likedCollections) }
        if playlistCount > 0 { sections.append(.playlists) }
        if hasDownloads { sections.append(.downloads) }
        if browseLoaded { sections.append(.browse) }
        if historyCount > 0 { sections.append(.history) }
        if sections.isEmpty { return [.empty] }
        return sections
    }
}
