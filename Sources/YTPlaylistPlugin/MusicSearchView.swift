import SwiftUI
import GnoixPluginKit
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Music search (1.0.9, Yingxia UI spec §5; 1.0.52 inline)
//
// Yingxia has no search page: the Music page IS the search page
// (`MusicView.swift:83` — `.catalogSearchable` on the page itself;
// typing live-searches with a 350 ms debounce, `MusicView.swift:90-97`,
// `MusicSearchModel.swift:37,83-89`, and the results show inline on
// the same page). This view is that page's search mode, embedded in
// the home page (`AlohaHomeView`): it mounts when the home search
// field is non-empty and unmounts when the field clears, so the
// field — the home's `.searchable` drawer — never moves and typing
// shows results immediately, with no push and no Return key needed.
// `query` and the submit token are the home's: the field lives
// there, so Return reaches this view as a token bump (Yingxia's
// `.onSearchSubmit`, `MusicView.swift:98-101`).
//
// Searches the four song catalogs in parallel — always all four, as
// Yingxia does (`MusicSearchModel.defaultCatalogs`,
// `MusicSearchModel.swift:66-70`); a 平台 (platform) filter menu
// right of 语言 (1.0.139, Jack's addition) narrows the merged
// results by platform without re-querying —
// and plays a result through the channel chain — the same
// `playCurrent` branch as a saved sourced playlist. The same query
// also searches albums and playlists (QQ + NetEase collections),
// YouTube videos/songs (1.0.138, Jack's addition — playable,
// above the Apple section) and Apple Music metadata (songs/albums
// — metadata only, no playback).
// The artists kind shows the named artist's songs, as Yingxia's
// does (`MusicSearchModel` searches songs `byArtist`, and `content`
// lists track rows for `.songs` and `.artists` alike —
// `MusicView.swift:302-316`); there are no artist cards on
// Yingxia's search page. Results can be saved as a playlist into
// the 收藏歌单 shelf through the picker's Add to Playlist (Yingxia
// `MusicPickerActions` / `MusicPlaylistMenu`), where they behave
// like any other saved list (except they never auto-sync: there
// is no upstream list to re-fetch).
//
// Below the field are the kind chips (songs / artists / albums /
// playlists — Yingxia `MusicSearchKind.filters`,
// `MusicCollections.swift:9`), then the filter row (Yingxia
// `MusicSearchFilter.facets`, `MusicSearchFilter.swift:33-39`):
// albums only the year, playlists none, songs and artists all
// three — year, genre and language. The 1.0.48 note that said
// "songs/artists only have language" was wrong: `facets(for:)`
// returns `Facet.allCases` for `.songs`, `.artists` and `.top`
// (see the correction on `filterFacets`). The year, genre and
// language a QQ search entry carries come from the listing
// itself (`time_public` / `genre` / `language` — Yingxia
// `QQMusicCatalog.track`, `MusicCatalog.swift:51-53`); a song no
// catalog labelled is hidden while a filter that needs the label
// is on (`MusicSearchFilter.swift:9-10`).
// The first filter on songs also fetches a second page per
// catalog, as Yingxia's `setFilter` does
// (`MusicSearchModel.swift:133-143`); later filter changes only
// narrow the results already fetched. Submitting the
// search auto-plays Yingxia's direct hit
// (`MusicMatching.directHit`) — songs kind only, and never while
// a catalog failed; a weak match never auto-plays.
//
// QQ search answers code 2001 to anonymous callers from datacenter
// IPs; on a phone (residential IP) it answers normally. A failure
// is shown as a banner row, not a blocking error, so the other
// platforms' results still play.

/// Which result kind the search page shows.
private enum SearchKind: String, CaseIterable {
    case songs, artists, albums, playlists

    /// Written out as a switch so every key is a literal
    /// `L.string` call (check-project.py verifies literal keys
    /// only — never build a key by interpolation or return it
    /// from a computed property).
    func title() -> String {
        switch self {
        case .songs: return L.string("search.kind.songs")
        case .artists: return L.string("search.kind.artists")
        case .albums: return L.string("search.kind.albums")
        case .playlists: return L.string("search.kind.playlists")
        }
    }
}

/// Genre filter values (Yingxia `MusicGenre`,
/// `MusicSearchFilter.swift:69-70`): QQ's fifteen genres, in its
/// order. Written out as a switch so every key is a literal
/// `L.string` call (check-project.py verifies literal keys only).
extension MusicGenre {
    func title() -> String {
        switch self {
        case .pop: return L.string("search.filter.genre.pop")
        case .rock: return L.string("search.filter.genre.rock")
        case .hipHop: return L.string("search.filter.genre.hiphop")
        case .rnb: return L.string("search.filter.genre.rnb")
        case .electronic: return L.string("search.filter.genre.electronic")
        case .folk: return L.string("search.filter.genre.folk")
        case .jazz: return L.string("search.filter.genre.jazz")
        case .blues: return L.string("search.filter.genre.blues")
        case .classical: return L.string("search.filter.genre.classical")
        case .country: return L.string("search.filter.genre.country")
        case .latin: return L.string("search.filter.genre.latin")
        case .metal: return L.string("search.filter.genre.metal")
        case .reggae: return L.string("search.filter.genre.reggae")
        case .soundtrack: return L.string("search.filter.genre.soundtrack")
        case .newAge: return L.string("search.filter.genre.newage")
        }
    }
}

/// Language filter values (Yingxia `MusicLanguage`,
/// `MusicSearchFilter.swift:96-97`): QQ's seven languages, in its
/// order — not the title's script. Written out as a switch so
/// every key is a literal `L.string` call.
extension MusicLanguage {
    func title() -> String {
        switch self {
        case .mandarin: return L.string("search.filter.language.mandarin")
        case .cantonese: return L.string("search.filter.language.cantonese")
        case .english: return L.string("search.filter.language.english")
        case .japanese: return L.string("search.filter.language.japanese")
        case .korean: return L.string("search.filter.language.korean")
        case .spanish: return L.string("search.filter.language.spanish")
        case .instrumental: return L.string("search.filter.language.instrumental")
        }
    }
}

/// Platform filter values (1.0.139, Jack): the four catalogs and
/// extension sources (merged rows keep every platform's ID in
/// `catalogIDs`, unioned by `MusicMatching.merge`, so a row
/// matches each platform that contributed it), plus the YouTube
/// and Apple Music sections.
private enum SearchPlatformFilter: Hashable {
    case catalog(MusicPlatform)
    case youtube
    case apple

    func title() -> String {
        switch self {
        case .catalog(let platform): return L.platformName(platform)
        case .youtube: return L.string("search.youtubeHeader")
        case .apple: return "Apple Music"
        }
    }
}

struct MusicSearchView: View {
    @ObservedObject var viewModel: AlohaViewModel
    /// The home page's search field (Yingxia `MusicView.query`,
    /// `MusicView.swift:12,83`): this view mounts when it is
    /// non-empty and unmounts when it clears, so typing shows
    /// results inline with no push.
    @Binding var query: String
    /// Bumped by the home page's Return key — its `.searchable`
    /// owns the field, so the submit travels in from outside
    /// (Yingxia `.onSearchSubmit`, `MusicView.swift:98-101`).
    @Binding var submitToken: Int
    @State private var selectedKind: SearchKind = .songs
    @State private var results: [PlaylistTrack] = []
    @State private var collections: [MusicCollection] = []
    /// YouTube videos/songs (1.0.138, Jack's addition — Yingxia
    /// has no YouTube search): playable tracks from the keyless
    /// InnerTube search, shown above the Apple Music metadata
    /// section in the songs kind. One list: the response does not
    /// label songs vs videos.
    @State private var youtubeTracks: [PlaylistTrack] = []
    @State private var appleSongs: [AppleMusicMetadata] = []
    @State private var appleAlbums: [AppleMusicMetadata] = []
    @State private var failures: [MusicPlatform] = []
    /// The per-platform reason, by platform, for the all-failed error state (Yingxia
    /// `MusicView.failureDetails`, `MusicView.swift:352-354`): the search that failed
    /// records the error each catalog threw, so the failure state can show it.
    @State private var failureDetails: [MusicPlatform: String] = [:]
    /// Whether the search's failure details are showing under the all-failed error
    /// state (Yingxia `StateMessage.showsDetails`, `StateViews.swift:60-62`).
    @State private var showsFailureDetails = false
    /// Several songs found at once (1.0.98) — Yingxia `MusicView.picker`
    /// (`MusicView.swift:36`, HEAD 1e1ac37): `MusicSongPicker(.list)`, shared with the
    /// cached page (`MusicSongPicker.swift`). The search page had no picker at the
    /// official release 36053c0; HEAD added it.
    @State private var picker = MusicSongPicker(.list)
    /// Local-only filters (never re-query a platform).
    @State private var decadeFilter: Int?
    @State private var genreFilter: MusicGenre?
    @State private var languageFilter: MusicLanguage?
    @State private var platformFilter: SearchPlatformFilter?
    @State private var isSearching = false
    @State private var hasSearched = false
    @State private var debounceTask: Task<Void, Never>?
    /// The settings sheet (Yingxia toolbar, `MusicView.swift:185`)
    /// and the import sheet (Yingxia toolbar import button,
    /// `MusicView.swift:189`, and the import suggestion,
    /// `MusicPlaylistImportView.swift:558`). The settings sheet
    /// lives on the home page — this view is embedded in it, so a
    /// second one here would double the toolbar button. The import
    /// sheet is this view's own copy of the home page's paste form
    /// — same view-model calls, same string keys — because the
    /// suggestion row that opens it lives on this view.
    @State private var showImportSheet = false
    /// The Yingxia import page, opened from the widened import
    /// suggestion (plan §5.1): a Yingxia-service playlist link
    /// or a multi-line song list opens `MusicPlaylistImportView`
    /// with the text as its initial text, while a YouTube/Spotify
    /// video link still opens the own-import sheet above.
    @State private var showImportPage = false
    @State private var importInitialText = ""
    /// An Apple album pushed from an Apple song row (the song's
    /// own album, synthesized from its collection ID).
    @State private var appleAlbumDestination: AppleMusicMetadata?
    /// The album/playlist whose page is open from the search
    /// results (1.0.47): a Button + `.navigationDestination`, NOT a
    /// NavigationLink — a List draws its own disclosure chevron
    /// beside every NavigationLink row, which stacked on
    /// `collectionRow`'s hand-drawn chevron (Yingxia's
    /// `MusicCollectionRow`, `MusicView.swift:820`) as a double `>>`.
    /// Same pattern as `appleAlbumDestination` above.
    @State private var selectedCollection: MusicCollection?
    /// The track offered to "Add to playlist".
    @State private var addToPlaylistTrack: PlaylistTrack?

    init(viewModel: AlohaViewModel, query: Binding<String>, submitToken: Binding<Int>) {
        self.viewModel = viewModel
        _query = query
        _submitToken = submitToken
    }

    // MARK: Filtered results (local only)

    /// Yingxia `MusicSearchFilter.admits`
    /// (`MusicSearchFilter.swift:18-24`): a filter that needs a
    /// label hides every song nobody labelled — a track with no
    /// year, genre or language only passes while that filter is
    /// off. Only QQ's entries carry the labels; the other
    /// catalogs' songs drop out while a filter is on, and the
    /// filtered-out state says why.
    private var filteredTracks: [PlaylistTrack] {
        results.filter { matchesDecade($0) && matchesGenre($0) && matchesLanguage($0) && matchesPlatform($0) }
    }

    /// YouTube rows carry no year/genre/language label, so a
    /// filter that needs one hides them — the same rule as the
    /// unlabelled catalog songs (`MusicSearchFilter.swift:9-10`).
    private var filteredYouTubeTracks: [PlaylistTrack] {
        youtubeTracks.filter { matchesDecade($0) && matchesGenre($0) && matchesLanguage($0) && matchesYouTubePlatform() }
    }

    private var filteredAppleSongs: [AppleMusicMetadata] {
        appleSongs.filter { matchesDecade($0) && matchesGenre($0) && matchesLanguage($0) && matchesApplePlatform() }
    }

    /// Yingxia `MusicSearchFilter.admits(collection)`
    /// (`MusicSearchFilter.swift:26-29`): albums carry only a
    /// year, and playlists none — the decade menu narrows
    /// albums, and playlists pass through untouched.
    private var filteredCollections: [MusicCollection] {
        collections.filter { ($0.kind == .album ? matchesDecade($0) : true) && matchesPlatform($0) }
    }

    private var filteredAppleAlbums: [AppleMusicMetadata] {
        appleAlbums.filter { matchesDecade($0) && matchesApplePlatform() }
    }

    /// Whether any filter is active right now.
    private var hasActiveFilters: Bool {
        decadeFilter != nil || genreFilter != nil || languageFilter != nil || platformFilter != nil
    }

    /// Whether the current kind shows anything after filtering
    /// while the unfiltered lists are non-empty (the
    /// "no matching results" state).
    private var filteredOutEverything: Bool {
        guard hasActiveFilters, hasSearched, !isSearching else { return false }
        switch selectedKind {
        case .songs:
            return (!results.isEmpty || !youtubeTracks.isEmpty) && filteredTracks.isEmpty && filteredYouTubeTracks.isEmpty && filteredAppleSongs.isEmpty
        case .artists:
            return !artistTracksBase.isEmpty && artistTracks.isEmpty
        case .albums:
            return (collections.contains { $0.kind == .album } || !appleAlbums.isEmpty)
                && filteredCollections.filter { $0.kind == .album }.isEmpty && filteredAppleAlbums.isEmpty
        case .playlists:
            return !collections.isEmpty && filteredCollections.filter { $0.kind == .playlist }.isEmpty
        }
    }

    /// The artists kind's songs (Yingxia `MusicMatching.byArtist`,
    /// `MusicMatching.swift:173-178`): the songs of the artist the
    /// query names — whole-name matches first, else partial — out
    /// of the language-filtered results, as Yingxia filters first
    /// and ranks by artist after (`MusicSearchModel` applies the
    /// filter to `allResults`, then `searchSongs(byArtist:)`).
    private var artistTracks: [PlaylistTrack] {
        tracksByArtist(filteredTracks)
    }

    /// The same, before the language filter — for the
    /// filtered-out check.
    private var artistTracksBase: [PlaylistTrack] {
        tracksByArtist(results)
    }


    /// Every catalog failed (Yingxia
    /// `MusicSearchModel.failed`, `MusicSearchModel.swift:29`):
    /// the search itself could not run, so the page shows the
    /// failure state instead of the empty state or the
    /// per-platform notices. All four catalogs are always asked
    /// (Yingxia has no platform picker), so "every" is all four
    /// — plus the extensions when any are enabled.
    private var allCatalogsFailed: Bool {
        guard hasSearched, !isSearching else { return false }
        guard [MusicPlatform.qq, .netease, .migu, .kuwo].allSatisfy({ failures.contains($0) }) else { return false }
        let extCatalogs = viewModel.extSources.catalogs()
        if !extCatalogs.isEmpty, !failures.contains(.ext) { return false }
        return true
    }

    /// Whether anything was found at all, in any kind, before filtering (Yingxia
    /// `MusicSearchModel.empty`, `MusicSearchModel.swift:30-31`: nothing found means the
    /// unfiltered results AND collections are empty). The per-platform notices show
    /// whenever that is false — a search that found songs but no albums still names the
    /// failed platforms while the albums kind is showing (Yingxia `content`,
    /// `MusicView.swift:311-313`).
    private var hasAnyResults: Bool {
        !results.isEmpty || !youtubeTracks.isEmpty || !collections.isEmpty || !appleSongs.isEmpty || !appleAlbums.isEmpty
    }

    /// The songs the picker acts on: the current kind's shown song list (Yingxia
    /// `MusicView` passes `search.results` to `.musicPickerBar`,
    /// `MusicView.swift:190`; here the songs and artists kinds show the filtered song
    /// lists, and the album/playlist kinds show no songs at all).
    private var pickerTracks: [PlaylistTrack] {
        switch selectedKind {
        case .songs: filteredTracks + filteredYouTubeTracks
        case .artists: artistTracks
        case .albums, .playlists: []
        }
    }

    /// The filter menus this kind offers. Yingxia's facets
    /// (`MusicSearchFilter.facets`, `MusicSearchFilter.swift:33-39`):
    /// playlists none, albums only the year, songs and artists all
    /// three. CORRECTION (1.0.54, Task E): the 1.0.48 note said
    /// songs/artists have only the language menu because "a track
    /// carries no year or genre". That was wrong on both halves:
    /// `facets(for:)` returns `Facet.allCases` for `.songs`,
    /// `.artists` and `.top`, and the QQ search listing DOES
    /// carry all three labels (`time_public` / `genre` /
    /// `language` — Yingxia `QQMusicCatalog.track`,
    /// `MusicCatalog.swift:51-53`, now parsed into
    /// `PlaylistTrack.year/genre/language`). Only the other
    /// catalogs' songs are unlabelled, and Yingxia hides those
    /// while a filter is on rather than hiding the menu.
    private var filterFacets: [SearchFacet] {
        switch selectedKind {
        // 平台 follows 语言's visibility (1.0.139): songs and
        // artists only. A platform picked there still narrows
        // albums/playlists when switching kinds (collections
        // carry their platform; Apple albums are Apple), the
        // same way the other filters persist across kinds.
        case .songs, .artists: [.decade, .genre, .language, .platform]
        case .albums: [.decade]
        case .playlists: []
        }
    }

    private enum SearchFacet {
        case decade, genre, language, platform
    }

    /// Yingxia `MusicSearchFilter.admits`
    /// (`MusicSearchFilter.swift:18-19`): a song with no year is
    /// hidden while a decade filter is on.
    private func matchesDecade(_ track: PlaylistTrack) -> Bool {
        guard let decade = decadeFilter else { return true }
        guard let year = track.year else { return false }
        return decade == 0 ? year < 1980 : year / 10 * 10 == decade
    }

    private func matchesDecade(_ collection: MusicCollection) -> Bool {
        guard let decade = decadeFilter else { return true }
        guard let year = collection.year, let yearValue = Int(year) else { return false }
        return decade == 0 ? yearValue < 1980 : yearValue / 10 * 10 == decade
    }

    private func matchesDecade(_ metadata: AppleMusicMetadata) -> Bool {
        guard let decade = decadeFilter else { return true }
        guard let year = metadata.year, let yearValue = Int(year) else { return false }
        return decade == 0 ? yearValue < 1980 : yearValue / 10 * 10 == decade
    }

    /// Yingxia `MusicSearchFilter.admits`
    /// (`MusicSearchFilter.swift:20`): a song with no genre is
    /// hidden while a genre filter is on.
    private func matchesGenre(_ track: PlaylistTrack) -> Bool {
        guard let genre = genreFilter else { return true }
        return track.genre == genre
    }

    /// Apple metadata carries no QQ-coded genre — its `genre` is
    /// a free-text iTunes name, not one of QQ's fifteen codes —
    /// so an Apple song is an unlabelled song for this filter:
    /// hidden while a genre filter is on (Yingxia
    /// `MusicSearchFilter.swift:9-10`). GAP: no iTunes-to-QQ
    /// genre mapping exists; mapping the free-text name would be
    /// invented, so it is left unmapped.
    private func matchesGenre(_ metadata: AppleMusicMetadata) -> Bool {
        genreFilter == nil
    }

    /// Yingxia `MusicSearchFilter.admits`
    /// (`MusicSearchFilter.swift:21`): a song with no language is
    /// hidden while a language filter is on. The language is
    /// QQ's label (国语/粤语/英语/…), not the title's script —
    /// the old script detector (中文 vs 其他语言) was invented
    /// and is gone.
    private func matchesLanguage(_ track: PlaylistTrack) -> Bool {
        guard let language = languageFilter else { return true }
        return track.language == language
    }

    /// Apple metadata carries no language label at all, so an
    /// Apple song is an unlabelled song for this filter: hidden
    /// while a language filter is on (Yingxia
    /// `MusicSearchFilter.swift:9-10`).
    private func matchesLanguage(_ metadata: AppleMusicMetadata) -> Bool {
        languageFilter == nil
    }

    /// Platform filter (1.0.139, Jack): a merged catalog row
    /// matches every platform that contributed it — `merge`
    /// unions the per-platform IDs into `catalogIDs`
    /// (`MusicMatching.union`), and the row's own source counts
    /// too (`MusicMatching.effectiveIDs`). YouTube/Apple picks
    /// hide the catalog rows entirely (their own sections show
    /// instead), and vice versa.
    private func matchesPlatform(_ track: PlaylistTrack) -> Bool {
        guard let platformFilter else { return true }
        guard case .catalog(let platform) = platformFilter else { return false }
        if track.catalogIDs?[platform] != nil { return true }
        return track.source?.rawValue == platform.rawValue
    }

    private func matchesPlatform(_ collection: MusicCollection) -> Bool {
        guard let platformFilter else { return true }
        guard case .catalog(let platform) = platformFilter else { return false }
        return collection.platform == platform
    }

    private func matchesYouTubePlatform() -> Bool {
        platformFilter == nil || platformFilter == .youtube
    }

    private func matchesApplePlatform() -> Bool {
        platformFilter == nil || platformFilter == .apple
    }

    /// Decade options, newest first (Yingxia
    /// `MusicDecade.allCases`, `MusicSearchFilter.swift:45-46`):
    /// all six, always — 2020 down to 1980, then everything
    /// before 1980 (0). Yingxia offers a decade even when the
    /// current results hold nothing from it; picking it shows
    /// the filtered-out state with Reset Filters.
    private var decadeOptions: [Int] {
        [2020, 2010, 2000, 1990, 1980, 0]
    }

    private func decadeLabel(_ decade: Int) -> String {
        // Chinese "2020 年代" / "1980 年以前", English "2020s" /
        // "Before 1980" (Yingxia `MusicDecade.name`,
        // `MusicSearchFilter.swift:52-55`, with "%@s" = "%@ 年代"
        // and "Before 1980" = "1980 年以前").
        if decade == 0 {
            return LanguageManager.isCurrentlyEnglish() ? "Before 1980" : "1980 年以前"
        }
        if LanguageManager.isCurrentlyEnglish() {
            return "\(decade)s"
        }
        return "\(decade) 年代"
    }

    private func clearFilters() {
        decadeFilter = nil
        genreFilter = nil
        languageFilter = nil
        platformFilter = nil
    }

    /// Yingxia `MusicSearchModel.setFilter`
    /// (`MusicSearchModel.swift:133-143`): the first filter on
    /// songs also searches again for a second page from each
    /// catalog, since a filter keeps only part of one page. A
    /// later filter change needs no new fetch — the results
    /// already hold both pages — and neither does a filter on
    /// the artists kind, which is always deep. Clearing a filter
    /// never re-fetches either (see `clearFilters`).
    private func setDecadeFilter(_ decade: Int?) {
        guard decade != decadeFilter else { return }
        let wasDeep = hasActiveFilters || selectedKind == .artists
        decadeFilter = decade
        if !wasDeep { Task { await runSearch() } }
    }

    private func setGenreFilter(_ genre: MusicGenre?) {
        guard genre != genreFilter else { return }
        let wasDeep = hasActiveFilters || selectedKind == .artists
        genreFilter = genre
        if !wasDeep { Task { await runSearch() } }
    }

    private func setLanguageFilter(_ language: MusicLanguage?) {
        guard language != languageFilter else { return }
        let wasDeep = hasActiveFilters || selectedKind == .artists
        languageFilter = language
        if !wasDeep { Task { await runSearch() } }
    }

    /// Same first-filter deep re-search as the other menus, so a
    /// platform pick also gets page 2 of that catalog.
    private func setPlatformFilter(_ platform: SearchPlatformFilter?) {
        guard platform != platformFilter else { return }
        let wasDeep = hasActiveFilters || selectedKind == .artists
        platformFilter = platform
        if !wasDeep { Task { await runSearch() } }
    }

    /// The artist's songs, whole-name matches first, else partial
    /// (Yingxia `MusicMatching.byArtist`,
    /// `MusicMatching.swift:173-178`).
    private func tracksByArtist(_ tracks: [PlaylistTrack]) -> [PlaylistTrack] {
        let whole = tracks.filter { artistMatchesQuery($0.artist, whole: true) }
        return whole.isEmpty ? tracks.filter { artistMatchesQuery($0.artist, whole: false) } : whole
    }

    /// Whether one artist string is the query's artist (Yingxia
    /// `MusicMatching.names`, `MusicMatching.swift:44-51`): the
    /// normalized name fits — whole or containing — or its pinyin
    /// does, when the query is Latin letters. The local
    /// `artistSet` splits a multi-artist listing, as Yingxia's
    /// `artists` array does.
    private func artistMatchesQuery(_ artist: String?, whole: Bool) -> Bool {
        let name = MusicMatching.normalize(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !name.isEmpty, let artist else { return false }
        let latinQuery = name.unicodeScalars.allSatisfy { $0.isASCII }
        for candidate in MusicMatching.artistSet(artist) {
            if whole ? candidate == name : candidate.contains(name) { return true }
            guard latinQuery else { continue }
            let spelled = MusicMatching.pinyin(candidate)
            guard !spelled.isEmpty else { continue }
            if whole ? spelled == name : spelled.contains(name) { return true }
        }
        return false
    }

    /// A playlist link in pasted text (Yingxia
    /// `MusicPlaylistLinks.find`, `MusicPlaylistLinks.swift:56`):
    /// the whole text, or any whitespace-separated token of it, as
    /// a YouTube/Spotify playlist reference. Returns the link
    /// itself — the import sheet's field takes the link, not the
    /// surrounding words, because the local importer parses the
    /// whole field. This is Aloha's OWN import only: a
    /// music.youtube.com link parses here too (the parser accepts
    /// that host), but it is a YouTube Music link, so the
    /// suggestion below sends it to the Yingxia import page
    /// instead (plan §5.1).
    private func importSuggestionLink(in text: String) -> (link: String, source: PlaylistSource)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let parsed = PlaylistURLParser.parse(input: trimmed) {
            return (trimmed, parsed.source)
        }
        for token in trimmed.split(whereSeparator: { $0.isWhitespace }) {
            if let parsed = PlaylistURLParser.parse(input: String(token)) {
                return (String(token), parsed.source)
            }
        }
        return nil
    }

    /// Whether the detected own-import link is a YouTube Music
    /// link (`music.youtube.com`): Yingxia's YouTube Music reader
    /// owns those (`MusicPlaylistReadersGlobal.swift:103-125`),
    /// not the own importer — a YouTube *video* playlist link
    /// keeps the own import, a YouTube Music link goes to the
    /// new import page. The two suggestions never show for the
    /// same text: the own one wins except for this host.
    private func isYouTubeMusicLink(_ link: String) -> Bool {
        link.lowercased().contains("music.youtube.com")
    }

    /// Whether the field holds something the Yingxia import page
    /// reads (plan §5.1): a Yingxia-service playlist link
    /// (`MusicPlaylistLinks.find`, `MusicPlaylistLinks.swift:56`)
    /// or a multi-line song list
    /// (`MusicPlaylistImportView.swift:558-587`: `link != nil ||
    /// trimmed.contains("\n")`). Checked only after the own
    /// import above has had its turn, so both suggestions never
    /// show for the same text.
    private func showsYingxiaImportSuggestion(in text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return MusicPlaylistLinks.find(in: trimmed) != nil || trimmed.contains("\n")
    }

    private func importServiceName(_ source: PlaylistSource) -> String {
        switch source {
        case .youtube: return "YouTube"
        case .spotify: return "Spotify"
        case .qq, .netease, .kuwo, .migu, .ext: return source.rawValue
        }
    }


    // MARK: Body

    var body: some View {
        List {
            importSuggestionSection

            // Yingxia `MusicView` (`MusicView.swift:74,76`): the
            // kind chips and the filters only show once something
            // is searched. With an empty field this view is not
            // mounted at all — the home page shows the recent
            // searches instead (`MusicView.swift:46-56`,
            // `AlohaHomeView.recentSearchChips`), so there is no
            // recent-searches section here.
            if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                kindChipsSection
                filterSection
            }

            if hasSearched, !failures.isEmpty, !allCatalogsFailed, hasAnyResults, !filteredOutEverything {
                Section {
                    // Yingxia `content` (`MusicView.swift:294-297`):
                    // one notice per failed platform, sorted by the
                    // platform's raw value.
                    ForEach(failures.sorted { $0.rawValue < $1.rawValue }, id: \.self) { platform in
                        // Yingxia `StatusNotice` (`GlassKit.swift:1010`):
                        // a filled warning triangle in amber, primary
                        // text, 14pt of tinted glass around it, 10pt
                        // below it before the results.
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(viewModel.settingsStore.settings.themeAmber)
                            Text(String(format: L.string("search.platformNoResponse"), L.platformName(platform)))
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .glassSurface(.regular.tint(viewModel.settingsStore.settings.themeAmber.opacity(0.12)), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .padding(.bottom, 10)
                    }
                    // (1.0.47) 0 vertical insets, 16 horizontal, so
                    // the notice lines up with the 16-inset result
                    // rows below it.
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }

            // Yingxia `content` (`MusicView.swift:280-281`): the spinner
            // only while busy with nothing found yet — a bare
            // ProgressView, full width, 80pt of vertical room.
            if isSearching, results.isEmpty, youtubeTracks.isEmpty, collections.isEmpty, appleSongs.isEmpty, appleAlbums.isEmpty {
                Section {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 80)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }

            switch selectedKind {
            case .songs:
                songsSections
            case .artists:
                artistsSection
            case .albums:
                albumsSection
            case .playlists:
                playlistsSection
            }

            if hasSearched, !isSearching {
                if filteredOutEverything {
                    // Yingxia `content` (`MusicView.swift:287-290`):
                    // `EmptyResults` with the decrease symbol, the
                    // filters message, and a Reset Filters action.
                    Section {
                        emptyState(symbol: "line.3.horizontal.decrease",
                                   title: L.string("search.noFilteredResults"),
                                   message: L.string("search.noFilteredResultsHint"),
                                   actionTitle: L.string("search.filter.clearAll"),
                                   actionSymbol: "arrow.counterclockwise",
                                   actionPerform: { clearFilters() },
                                   settings: viewModel.settingsStore.settings)
                    }
                } else if results.isEmpty, youtubeTracks.isEmpty, collections.isEmpty, appleSongs.isEmpty, appleAlbums.isEmpty {
                    if allCatalogsFailed {
                        // Every catalog failed: Yingxia's `ErrorState` with the
                        // per-platform failure details (`MusicView.swift:299-302`,
                        // `failureDetails` `:352-354`), not a generic empty state.
                        // There is no shared `ErrorState` in this plugin (the local
                        // `emptyState` has no details slot), so the state is built
                        // here on the same look: the problem-tone disc, title,
                        // message, Retry, and the details on demand.
                        Section {
                            searchErrorState()
                        }
                    } else {
                        // Yingxia `content` (`MusicView.swift:291-292`):
                        // `EmptyResults` with the music-note symbol.
                        Section {
                            emptyState(symbol: "music.note",
                                       title: L.string("search.noSongs"),
                                       message: L.string("search.noSongsHint"),
                                       settings: viewModel.settingsStore.settings)
                        }
                    }
                }
            }
        }
        // The theme canvas (1.0.35, Yingxia `screenBackdrop`):
        // painted behind this page's own List, inside the
        // stack, with the List's own background hidden — and a
        // plain List, so its rows stay transparent: the default
        // grouped List drew opaque section cards over the
        // canvas, and this page showed no theme on device
        // (Jack 2026-12-08 15:17 HST). The frame is Yingxia's
        // `screenBackdrop` itself, which sizes the canvas to
        // the whole page. (1.0.39) The 1.0.37 round put
        // `.listRowBackground(Color.clear)` on the List itself;
        // that never reaches the rows — the modifier belongs on
        // the row — so on device the sections still rendered as
        // white boxes with hairline separators (Jack 2026-12-08
        // 15:39 HST). (1.0.40) The 1.0.39 fix put the modifiers
        // on the Section instead; CI plugin-ios rejected that
        // (Build #255), so they now sit on each row / ForEach.
        .listStyle(.plain)
        // (1.0.111) Yingxia's search content is a LazyVStack with
        // 2pt row spacing (`MusicView.swift:77,418-422`, HEAD
        // 903fe33), so a plain text row takes only its own height.
        // A List's default minimum row height padded the Select
        // row into a tall empty band (Jack 2026-12-10); rows here
        // already carry Yingxia's explicit insets/padding.
        .environment(\.defaultMinListRowHeight, 0)
        // (1.0.47) Yingxia's sections sit 2pt apart
        // (`MusicLayout.rowSpacing`, `MusicView.swift:400-404`): the
        // List default put ~37pt between the chips/filter rows and
        // the first result row. With the 2pt section spacing and
        // the first row's 1pt top inset, the gap above the first
        // result row is 2 + 1 + 6 = 9pt (Yingxia: 2 + 6 = 8pt).
        .listSectionSpacing(2)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ThemeBackdrop(settings: viewModel.settingsStore.settings) }
        // No navigation title, no field, no toolbar of its own:
        // this view is embedded in the home page, which owns the
        // `.searchable` drawer, the title and the toolbar
        // (Yingxia's Music page carries all three itself,
        // `MusicView.swift:83,185-197`).
        // (1.0.54) Yingxia `musicPlayerInset`: this List carries its
        // own strip inset (gap 16 — a List has no page padding, so
        // the 16pt `pageContainer` bottom gutter lives here).
        // Applied after the picker inset, so the strip sits at the
        // very bottom with the picker bar above it.
        .alohaPlayerInset(player: viewModel.player, contentGap: 16)
        // (1.0.98) The edit mode's bar while the picker is active —
        // Yingxia `.musicPickerBar(picker, tracks: search.results)`
        // (`MusicView.swift:190`): pinned to the bottom of the page.
        // The mini-player inset above stays: the two bottom insets
        // stack, bar at the very bottom.
        .musicPickerBar(picker, tracks: pickerTracks, viewModel: viewModel, player: viewModel.player)
        // Return reaches this view as a token bump from the home
        // page (its `.searchable` owns the field): remember the
        // query, run at once, auto-play the direct hit — Yingxia
        // `.onSearchSubmit` (`MusicView.swift:98-101`).
        .onChange(of: submitToken) { _ in
            submitSearch()
        }
        // Yingxia `.onChange(of: query)` (`MusicView.swift:90-97`):
        // every keystroke searches after the typing pause
        // (`MusicSearchModel` debounce, 350 ms,
        // `MusicSearchModel.swift:37`).
        // `initial: true` runs the same path for the keystroke
        // this view mounted on — the first keystroke debounces
        // like every other, instead of firing at once. Busy is
        // set while the pause runs, as Yingxia's `search()` sets
        // `busy = true` up front (`MusicSearchModel.swift:89`),
        // so the spinner shows during the first pause too.
        .onChange(of: query, initial: true) { _, newValue in
            // Yingxia `.onChange(of: search.query)`
            // (`MusicView.swift:191`): a changed query ends the edit
            // mode — the picked songs belong to the old results.
            picker.end()
            debounceTask?.cancel()
            let text = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                results = []
                youtubeTracks = []
                collections = []
                appleSongs = []
                appleAlbums = []
                failures = []
                failureDetails = [:]
                hasSearched = false
                isSearching = false
                return
            }
            isSearching = true
            debounceTask = Task {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                await runSearch()
            }
        }
        .onChange(of: selectedKind) { _ in
            // (1.0.98) Switching kinds keeps the filters: Yingxia's
            // filter is one shared `MusicSearchFilter` that "stays on
            // for the next query until changed" (`MusicSearchModel.swift:10`),
            // and `search(kind:)` never touches it (`:83-87`). A filter
            // still narrows the new kind's results through the same
            // `matchesDecade`/`matchesGenre`/`matchesLanguage` gates.
            // The edit mode ends with the kind (Yingxia
            // `.onChange(of: search.kind)`, `MusicView.swift:192`).
            picker.end()
            // Yingxia's chip tap re-searches at once with the new
            // kind (`MusicView.swift:259`:
            // `search.search(query, kind: kind, immediately: true)`).
            Task { await runSearch() }
        }
        .navigationDestination(isPresented: Binding(
            get: { appleAlbumDestination != nil },
            set: { if !$0 { appleAlbumDestination = nil } }
        )) {
            if let album = appleAlbumDestination {
                AppleMusicAlbumView(metadata: album, viewModel: viewModel)
            }
        }
        .navigationDestination(isPresented: Binding(
            get: { selectedCollection != nil },
            set: { if !$0 { selectedCollection = nil } }
        )) {
            if let collection = selectedCollection {
                MusicCollectionView(collection: collection, viewModel: viewModel)
            }
        }
        .sheet(item: $addToPlaylistTrack) { track in
            AddToPlaylistSheet(track: track, viewModel: viewModel)
        }
        .sheet(isPresented: $showImportSheet) {
            importSheet
        }
        .navigationDestination(isPresented: $showImportPage) {
            MusicPlaylistImportView(viewModel: viewModel, initialText: importInitialText)
        }
    }

    /// The import paste sheet: Aloha's own-import form — same
    /// field, same view-model calls, same string keys as the
    /// own-import block on the import page. The suggestion row
    /// opens it; the suggestion pre-fills the field with the
    /// detected link. (1.0.110) The home page's copy of this
    /// sheet is gone with its import row; the toolbar Import
    /// button opens the import page instead.
    private var importSheet: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        TextField(L.string("home.urlPlaceholder"), text: $viewModel.urlText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                        Button(L.string("home.paste")) { viewModel.pasteFromClipboard() }
                    }
                    Button {
                        Task {
                            await viewModel.addPlaylist()
                            if viewModel.errorKey == nil {
                                showImportSheet = false
                            }
                        }
                    } label: {
                        if viewModel.isAdding {
                            ProgressView(L.string("home.adding"))
                        } else {
                            Text(L.string("home.add"))
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .disabled(viewModel.isAdding || viewModel.urlText.isEmpty)
                    if let errorKey = viewModel.errorKey {
                        Label(L.string(errorKey), systemImage: "exclamationmark.triangle")
                            .foregroundStyle(viewModel.player.themeAmber)
                    }
                } footer: {
                    Text(L.string("home.importHint"))
                }
            }
            .modifier(ThemeSettingsRows(settings: viewModel.settingsStore.settings))
            // (1.0.125) The theme's accent, Classic included —
            // no system-blue form tint (Jack 2026-12-11).
            .tint(viewModel.settingsStore.settings.themeAccent)
            .scrollContentBackground(.hidden)
            .background { ThemeBackdrop(settings: viewModel.settingsStore.settings) }
            .navigationTitle(L.string("home.importPlaylist"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L.string("videoplayer.done")) { showImportSheet = false }
                }
            }
        }
    }

    /// A playlist link pasted or typed into the search field
    /// offers to import it (Yingxia `MusicImportSuggestion`,
    /// `MusicPlaylistImportView.swift:558-587`): the download
    /// glyph in a 48pt accent tile, the import title, the service's
    /// playlist as the subtitle, a chevron — 6pt of row padding
    /// and 12pt below it before the next row. It sits first on the
    /// page, above the kind chips (`MusicView.swift:71`).
    /// Widened (plan §5.1): a YouTube/Spotify video link still
    /// opens Aloha's own import sheet, while a Yingxia-service
    /// link or a multi-line song list opens the new import page
    /// (`MusicImportSuggestion`). The two never show for the same
    /// text: the own link wins, except a music.youtube.com link,
    /// which is a YouTube Music link and goes to the new page.
    @ViewBuilder
    private var importSuggestionSection: some View {
        if let link = importSuggestionLink(in: query), !isYouTubeMusicLink(link.link) {
            Section {
                Button {
                    viewModel.urlText = link.link
                    showImportSheet = true
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 48 * 0.38, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 48, height: 48)
                            .background(viewModel.player.themeAccent.gradient, in: RoundedRectangle(cornerRadius: 48 * 0.3, style: .continuous))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L.string("home.importPlaylist")).font(.headline).lineLimit(1).foregroundStyle(.primary)
                            Text(String(format: L.string("search.importSuggestion"), importServiceName(link.source)))
                                .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.bottom, 10)
                .listRowInsets(EdgeInsets(top: 1, leading: 16, bottom: 1, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .accessibilityIdentifier("music.import.suggestion")
            }
        } else if showsYingxiaImportSuggestion(in: query) {
            Section {
                MusicImportSuggestion(text: query, viewModel: viewModel) { initial in
                    importInitialText = initial
                    showImportPage = true
                }
                .padding(.bottom, 10)
                .listRowInsets(EdgeInsets(top: 1, leading: 16, bottom: 1, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
    }

    // MARK: Kind chips + filters

    private var kindChipsSection: some View {
        Section {
            ScrollStrip {
                GlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(SearchKind.allCases, id: \.self) { kind in
                            Button {
                                selectedKind = kind
                            } label: {
                                Text(kind.title())
                            }
                            // (1.0.52) Yingxia `FilterChipStyle` fills a
                            // selected chip with `Brand.accent`
                            // (`GlassKit.swift:1032-1035`): the untinted
                            // default here is the system accent, so the
                            // selected kind chip filled blue under every
                            // colour theme instead of the theme colour.
                            .buttonStyle(GlassChipStyle(selected: selectedKind == kind, tint: viewModel.player.themeAccent))
                        }
                    }
                }
                // Yingxia `kinds` (`MusicView.swift:254-267`): the
                // chips sit in a GlassGroup with 4pt of vertical
                // room, and the row carries 8pt below it.
                .padding(.vertical, 4)
            }
            .padding(.bottom, 8)
            // (1.0.47) The chips row's own insets are 0 vertical
            // (they must not add to the 8) and 16 horizontal, so it
            // lines up with the 16-inset result rows below it.
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    /// The filter menus the current kind can use. Yingxia's
    /// facets (`MusicSearchFilter.swift:33-39`): playlists none,
    /// albums only the year, songs and artists all three — year,
    /// genre, language, in that order (`Facet.allCases`). The row
    /// renders only when the kind has a facet at all, as Yingxia's
    /// `filters` does (`MusicView.swift:269-275`) — the playlists
    /// kind shows no filters row. There is no section header:
    /// Yingxia's filters row has none. 平台 (1.0.139, Jack) sits
    /// right of 语言 in the same menu form; Yingxia has no such
    /// menu (it always searches all four catalogs,
    /// `MusicSearchModel.swift:66-70`), and neither does the
    /// filtering re-query — every platform is already searched.
    @ViewBuilder
    private var filterSection: some View {
        if !filterFacets.isEmpty {
            Section {
                // Yingxia `filters` (`MusicView.swift:269-275`): a
                // ChipRow of the menus with 4pt of vertical room
                // and 8pt below it.
                ScrollStrip {
                    GlassGroup(spacing: 8) {
                        HStack(spacing: 8) {
                            if filterFacets.contains(.decade) {
                                Menu {
                                    filterCheckedItem(L.string("search.filter.any"), on: decadeFilter == nil) {
                                        setDecadeFilter(nil)
                                    }
                                    ForEach(decadeOptions, id: \.self) { decade in
                                        filterCheckedItem(decadeLabel(decade), on: decadeFilter == decade) {
                                            setDecadeFilter(decade)
                                        }
                                    }
                                } label: {
                                    filterMenuLabel(
                                        title: L.string("search.filter.decade"),
                                        selected: decadeFilter.map { decadeLabel($0) }
                                    )
                                }
                                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                            }
                            if filterFacets.contains(.genre) {
                                Menu {
                                    filterCheckedItem(L.string("search.filter.any"), on: genreFilter == nil) {
                                        setGenreFilter(nil)
                                    }
                                    ForEach(MusicGenre.allCases, id: \.self) { genre in
                                        filterCheckedItem(genre.title(), on: genreFilter == genre) {
                                            setGenreFilter(genre)
                                        }
                                    }
                                } label: {
                                    filterMenuLabel(
                                        title: L.string("search.filter.genre"),
                                        selected: genreFilter.map { $0.title() }
                                    )
                                }
                                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                            }
                            if filterFacets.contains(.language) {
                                Menu {
                                    filterCheckedItem(L.string("search.filter.any"), on: languageFilter == nil) {
                                        setLanguageFilter(nil)
                                    }
                                    ForEach(MusicLanguage.allCases, id: \.self) { language in
                                        filterCheckedItem(language.title(), on: languageFilter == language) {
                                            setLanguageFilter(language)
                                        }
                                    }
                                } label: {
                                    filterMenuLabel(
                                        title: L.string("search.filter.language"),
                                        selected: languageFilter.map { $0.title() }
                                    )
                                }
                                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                            }
                            if filterFacets.contains(.platform) {
                                Menu {
                                    filterCheckedItem(L.string("search.filter.platform.all"), on: platformFilter == nil) {
                                        setPlatformFilter(nil)
                                    }
                                    ForEach([MusicPlatform.qq, .netease, .migu, .kuwo], id: \.self) { platform in
                                        filterCheckedItem(L.platformName(platform), on: platformFilter == .catalog(platform)) {
                                            setPlatformFilter(.catalog(platform))
                                        }
                                    }
                                    if !viewModel.extSources.catalogs().isEmpty {
                                        filterCheckedItem(L.platformName(.ext), on: platformFilter == .catalog(.ext)) {
                                            setPlatformFilter(.catalog(.ext))
                                        }
                                    }
                                    filterCheckedItem(SearchPlatformFilter.youtube.title(), on: platformFilter == .youtube) {
                                        setPlatformFilter(.youtube)
                                    }
                                    filterCheckedItem(SearchPlatformFilter.apple.title(), on: platformFilter == .apple) {
                                        setPlatformFilter(.apple)
                                    }
                                } label: {
                                    filterMenuLabel(
                                        title: L.string("search.filter.platform"),
                                        selected: platformFilter.map { $0.title() }
                                    )
                                }
                                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                            }
                            if hasActiveFilters {
                                Button {
                                    clearFilters()
                                } label: {
                                    Image(systemName: "xmark")
                                        .frame(width: 38, height: 38)
                                        .glassSurface(.regular, in: Circle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(L.string("search.filter.clearAll"))
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                .padding(.bottom, 8)
                // (1.0.47) 0 vertical insets, 16 horizontal, so the
                // row lines up with the 16-inset result rows below
                // it.
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
    }

    /// A filter menu item with Yingxia's checkmark on the chosen
    /// value (`MusicView.swift:395-397` `checked()`).
    @ViewBuilder
    private func filterCheckedItem(_ text: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if on {
                Label(text, systemImage: "checkmark")
            } else {
                Text(text)
            }
        }
    }

    /// A filter menu's label: the menu name, or the chosen value
    /// once one is picked — Yingxia `FilterChipLabel`
    /// (`DiscoverSearchFilters.swift:233`, iOS): 15pt text with a
    /// 13pt chevron, 14pt horizontal padding, 38pt high, plain
    /// regular glass capsule. A chosen filter shows its value as
    /// the title; the label itself never tints.
    private func filterMenuLabel(title: String, selected: String?) -> some View {
        HStack(spacing: 8) {
            Text(selected ?? title)
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 13, weight: .semibold))
        }
        .font(.system(size: 15))
        .padding(.horizontal, 14)
        .frame(height: 38)
        .glassSurface(.regular, in: Capsule())
    }

    // MARK: Result sections

    @ViewBuilder
    private var songsSections: some View {
        if !filteredTracks.isEmpty {
            Section {
                selectButtonRow(tracks: filteredTracks)
                searchTrackRows(filteredTracks)
                // (1.0.47) Yingxia's row rhythm
                // (`MusicView.swift:400-404,614`): 2pt between rows, 6pt
                // above and below an unnumbered row, so cover to
                // cover is 6 + 2 + 6 = 14pt. A List stacks its rows
                // at 0, so each row takes 1pt of inset top and
                // bottom (6 + 1 + 1 + 6 = 14pt). Leading/trailing
                // 16 is `Layout.gutter`.
                .listRowInsets(EdgeInsets(top: 1, leading: 16, bottom: 1, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
        // YouTube (1.0.138) above Apple Music, as Jack asked:
        // same section header form as Apple's, same track rows
        // (tap plays the YouTube list as the queue, heart/menu/
        // picker included via `searchTrackRows`).
        if !filteredYouTubeTracks.isEmpty {
            Section {
                if filteredTracks.isEmpty {
                    selectButtonRow(tracks: filteredYouTubeTracks)
                }
                searchTrackRows(filteredYouTubeTracks)
                .listRowInsets(EdgeInsets(top: 1, leading: 16, bottom: 1, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } header: {
                Text(L.string("search.youtubeHeader"))
            }
        }
        if !filteredAppleSongs.isEmpty {
            Section {
                ForEach(filteredAppleSongs) { song in
                    Button {
                        openAppleAlbum(for: song)
                    } label: {
                        appleRow(song)
                    }
                    .buttonStyle(.plain)
                }
                .listRowInsets(EdgeInsets(top: 1, leading: 16, bottom: 1, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } header: {
                Text(L.string("search.appleHeader"))
            } footer: {
                Text(L.string("apple.metadataOnlyNote"))
            }
        }
    }

    /// The artists kind's songs (Yingxia `content`,
    /// `MusicView.swift:302-316`: `.songs` and `.artists` both
    /// list track rows — the artists kind is the named artist's
    /// songs, `MusicSearchModel` searching `byArtist`). The
    /// artist's own page is still one tap away, from a track's
    /// "View Artist" menu item. There are no artist cards on
    /// Yingxia's search page.
    @ViewBuilder
    private var artistsSection: some View {
        if !artistTracks.isEmpty {
            Section {
                selectButtonRow(tracks: artistTracks)
                searchTrackRows(artistTracks)
                // Same 1pt/16pt row insets as the song rows:
                // 6pt of row padding above and below, 2pt between
                // rows (6 + 1 + 1 + 6 = 14pt cover to cover,
                // Yingxia `MusicView.swift:400-404,614`).
                .listRowInsets(EdgeInsets(top: 1, leading: 16, bottom: 1, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
    }


    /// The right-aligned "Select" above the song rows (1.0.98) — Yingxia `content`
    /// (`MusicView.swift:320-332`, HEAD 903fe33): shown for the songs and artists
    /// kinds while there are results and the edit mode is off; the bar's Done ends
    /// the mode instead. A plain text button, not `MusicSelectButton`: Yingxia's
    /// search page uses the plain form here, while the icon form lives in page
    /// headers (e.g. the cached page). (1.0.111) It is the first row of the
    /// results section, as Yingxia's HStack is one LazyVStack row above the track
    /// rows: its own Section added another section gap above and below, and the
    /// List's minimum row height centred the text in a tall empty band. Zero
    /// vertical insets plus the List's zero minimum row height leave Yingxia's
    /// rhythm: filters' 8pt bottom padding + 2pt spacing above, then the first
    /// track row's 1pt inset + 6pt padding below.
    @ViewBuilder
    private func selectButtonRow(tracks: [PlaylistTrack]) -> some View {
        if !picker.active, !tracks.isEmpty {
            HStack {
                Spacer()
                Button(L.string("picker.select")) { withAnimation(.smooth(duration: 0.2)) { picker.begin() } }
                    .buttonStyle(.borderless)
                    .font(.subheadline.weight(.medium))
                    .accessibilityIdentifier("music.select")
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    /// The track rows of a search kind (1.0.98) — Yingxia `MusicTrackRow`
    /// (`MusicView.swift:587-590`): the row IS a Button, so it reads as a button to
    /// VoiceOver and gives tap feedback; while the picker is on, the tap picks the song
    /// instead of playing it (`MusicTrackRow`'s `action` does that switch). The heart
    /// stays tappable without triggering the row tap: it sits beside the row's Button,
    /// not inside it, exactly as Yingxia's row + `MusicRowHeart` arrangement does
    /// (`MusicView.swift:580-584`). The long-press menu stays shut while picking — on
    /// iOS Yingxia's picking branch of the row's context menu is empty
    /// (`MusicView.swift:636-645`).
    @ViewBuilder
    private func searchTrackRows(_ tracks: [PlaylistTrack]) -> some View {
        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
            MusicTrackRow(track: track, viewModel: viewModel, picker: picker, pickable: tracks,
                          menuContent: AnyView(searchTrackMenu(track, in: tracks, index: index))) {
                playTracks(tracks, from: index)
            }
        }
    }


    @ViewBuilder
    private var albumsSection: some View {
        let albums = filteredCollections.filter { $0.kind == .album }
        if !albums.isEmpty {
            Section {
                ForEach(albums) { collection in
                    Button {
                        selectedCollection = collection
                    } label: {
                        collectionRow(collection)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        collectionRowMenu(collection)
                    }
                }
                // (1.0.47) Same 1pt/16pt row insets as the song
                // rows: Yingxia's collection rows sit 6pt above
                // and below with 2pt between them
                // (`MusicView.swift:400-404,820-852`).
                .listRowInsets(EdgeInsets(top: 1, leading: 16, bottom: 1, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
        if !filteredAppleAlbums.isEmpty {
            Section {
                ForEach(filteredAppleAlbums) { album in
                    NavigationLink {
                        AppleMusicAlbumView(metadata: album, viewModel: viewModel)
                    } label: {
                        appleRow(album)
                    }
                }
                .listRowInsets(EdgeInsets(top: 1, leading: 16, bottom: 1, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } header: {
                Text(L.string("search.appleHeader"))
            } footer: {
                Text(L.string("apple.metadataOnlyNote"))
            }
        }
    }

    @ViewBuilder
    private var playlistsSection: some View {
        let playlists = filteredCollections.filter { $0.kind == .playlist }
        if !playlists.isEmpty {
            Section {
                ForEach(playlists) { collection in
                    Button {
                        selectedCollection = collection
                    } label: {
                        collectionRow(collection)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        collectionRowMenu(collection)
                    }
                }
                // (1.0.47) Same 1pt/16pt row insets as the song
                // rows: Yingxia's collection rows sit 6pt above
                // and below with 2pt between them
                // (`MusicView.swift:400-404,820-852`).
                .listRowInsets(EdgeInsets(top: 1, leading: 16, bottom: 1, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
    }

    /// The search row's long-press menu, in Yingxia's order
    /// (`MusicView.swift:632-650`): Like, Play Next, Add to Up
    /// Next, Add to Playlist, View Artist, View Album, Play MV,
    /// then Download after a divider. Icons are Yingxia's:
    /// artist "music.mic", album "square.stack", MV
    /// "music.note.tv" (`MusicVideoViews.swift:70`).
    @ViewBuilder
    private func searchTrackMenu(_ track: PlaylistTrack, in tracks: [PlaylistTrack], index: Int) -> some View {
        Button {
            Task { await viewModel.toggleLike(track: track) }
        } label: {
            Label(
                L.string(viewModel.isLikedSync(track: track) ? "favorites.unlike" : "favorites.like"),
                systemImage: viewModel.isLikedSync(track: track) ? "heart.slash" : "heart")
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
        Button {
            playMusicVideo(for: track, in: tracks, at: index)
        } label: {
            Label(L.string("search.playMV"), systemImage: "music.note.tv")
        }
        Divider()
        Button {
            Task { await viewModel.player.download(track: track) }
        } label: {
            Label(L.string("search.download"), systemImage: "arrow.down.to.line")
        }
    }

    /// Play a row's MV: the player only plays the MV of the
    /// current track, so a non-playing row starts playing first
    /// and its MV opens once the track is current.
    private func playMusicVideo(for track: PlaylistTrack, in tracks: [PlaylistTrack], at index: Int) {
        if viewModel.player.currentTrack?.videoId == track.videoId {
            viewModel.player.openMusicVideo()
            return
        }
        playTracks(tracks, from: index)
        Task {
            try? await Task.sleep(for: .milliseconds(800))
            if viewModel.player.currentTrack?.videoId == track.videoId {
                viewModel.player.openMusicVideo()
            }
        }
    }

    // MARK: Search

    /// Submit (return key / search button): record the recent
    /// search, run it, then auto-play Yingxia's direct hit — songs
    /// kind only (`MusicView.swift:99` sets `autoPlayQuery` only
    /// for `.songs` and `.top`; iOS has no `.top`), never while a
    /// catalog failed (`MusicSearchModel` leaves `directHit` nil
    /// while `failures` is non-empty), and never for a query the
    /// field has already moved past (typing clears
    /// `autoPlayQuery`, `MusicView.swift:91`). A weak match never
    /// auto-plays.
    private func submitSearch() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        debounceTask?.cancel()
        viewModel.recentSearches.add(text)
        Task {
            await runSearch()
            guard selectedKind == .songs, failures.isEmpty,
                  query.trimmingCharacters(in: .whitespacesAndNewlines) == text,
                  let hit = directHitTrack(query: text),
                  let index = filteredTracks.firstIndex(where: { $0.id == hit.id }) else { return }
            playTracks(filteredTracks, from: index)
        }
    }

    /// The one track the query clearly means (Yingxia
    /// `MusicMatching.directHit`, `MusicMatching.swift:183-209`):
    /// the top result's version tags match the query's, its core
    /// title is the query or the query names its title and artist,
    /// no other same-title song competes, and its duration group
    /// outnumbers any other. (1.0.98) The title is `baseTitle` and
    /// the query is `coreQuery`, exactly as Yingxia's reads them
    /// (`:186`): a bare version word in the query ("晴天 live")
    /// is stripped before the title check, so it hits where the
    /// old `normalize(query)` missed. `MusicVersionTag.tags(in:)`
    /// for the title's tags and `tags(inQuery:)` for the query's
    /// (`MusicMatching.swift:63-79`), `durationSeconds` with the
    /// `max(3 s, 2%)` tolerance (`MusicMatching.swift:91`).
    private func directHitTrack(query: String) -> PlaylistTrack? {
        let ranked = filteredTracks
        guard let top = ranked.first else { return nil }
        let wanted = MusicVersionTag.tags(inQuery: query)
        guard MusicVersionTag.tags(in: top.title) == wanted else { return nil }
        let title = MusicMatching.baseTitle(top.title)
        let core = MusicMatching.coreQuery(query)
        guard !title.isEmpty, !core.isEmpty else { return nil }
        let artists = MusicMatching.artistSet(top.artist)
        let namesArtist = core != title && core.contains(title) && artists.contains { core.contains($0) }
            && core.count <= title.count + (artists.map(\.count).max() ?? 0) + 2
        guard core == title || namesArtist else { return nil }
        // A title that is the whole query is no clear hit while
        // another result's title starts or ends the query: the
        // query may be title plus artist.
        if core == title, ranked.contains(where: { other in
            let shorter = MusicMatching.baseTitle(other.title)
            return !shorter.isEmpty && shorter != title && (core.hasPrefix(shorter) || core.hasSuffix(shorter))
        }) { return nil }
        let peers = ranked.filter {
            MusicMatching.baseTitle($0.title) == title
                && MusicVersionTag.tags(in: $0.title) == MusicVersionTag.tags(in: top.title)
        }
        let ownPeers = peers.filter { !artists.isDisjoint(with: MusicMatching.artistSet($0.artist)) }
        // Another artist's song of this title competes when the
        // query named no artist.
        if !namesArtist && ownPeers.count < peers.count { return nil }
        guard let length = top.durationSeconds else { return ownPeers.count == 1 ? top : nil }
        func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= max(3, 0.02 * max(a, b)) }
        let timed = ownPeers.compactMap(\.durationSeconds)
        let topGroup = timed.filter { close($0, length) }.count
        let largestOther = timed.filter { !close($0, length) }
            .map { other in timed.filter { close($0, other) }.count }.max() ?? 0
        return topGroup > largestOther ? top : nil
    }

    /// One catalog's song search, deep when asked (Yingxia
    /// `searchesDeep`, `MusicSearchModel.swift:145-151`): page 1,
    /// plus page 2 when a filter is active, so filtered searches
    /// still find songs past the first page. A failed page 2
    /// still returns page 1; a failed page 1 returns the error, so
    /// the all-failed state can show what each catalog said
    /// (Yingxia `MusicView.failureDetails`, `MusicView.swift:352-354`).
    private static func searchDeep<C: MusicCatalogSource>(_ catalog: C, _ query: String, deep: Bool) async -> Result<[PlaylistTrack], Error> {
        do {
            let first = try await catalog.search(query, page: 1)
            guard deep, let second = try? await catalog.search(query, page: 2) else { return .success(first) }
            return .success(first + second)
        } catch {
            return .failure(error)
        }
    }

    private func runSearch() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        isSearching = true
        hasSearched = true
        // Yingxia `search()` clears the failures up front
        // (`MusicSearchModel.swift:89`): a re-search never shows
        // the last run's notices while it is still running.
        failures = []
        failureDetails = [:]
        showsFailureDetails = false
        defer { isSearching = false }
        // Songs: all four catalogs in parallel, plus the
        // enabled extensions (Phase 4). Yingxia always asks all
        // four (`MusicSearchModel.defaultCatalogs`,
        // `MusicSearchModel.swift:66-70`) — there is no picker.
        // The merge order is fixed
        // (QQ, NetEase, Migu, Kuwo — Yingxia's order) rather than
        // task-completion order, so a result keeps its place
        // between searches; `merge(query:)` ranks exact matches
        // first (see MusicMatching). When a filter is active,
        // search deep (Yingxia `searchesDeep`,
        // `MusicSearchModel.swift:145-151`): songs fetch a second
        // page per catalog, because the filter throws most of
        // page 1 away. `merge` dedups across the two pages. The
        // artists kind is always deep in Yingxia (same lines):
        // an artist's songs fill more than one page.
        let extCatalogs = viewModel.extSources.catalogs()
        // YouTube runs alongside the catalogs (1.0.138) and is
        // best-effort like Apple: a failure (bot-check included)
        // leaves its section empty, never blocks the rest. The
        // debounce task's cancellation reaches it through the
        // structured `async let` when a new query supersedes.
        async let youtube = (try? await InnerTubeClient().searchTracks(query: text)) ?? []
        let deep = hasActiveFilters || selectedKind == .artists
        let perPlatform = await withTaskGroup(of: (MusicPlatform, Result<[PlaylistTrack], Error>).self) { group in
            group.addTask { (.qq, await Self.searchDeep(QQMusicCatalog(), text, deep: deep)) }
            group.addTask { (.netease, await Self.searchDeep(NeteaseMusicCatalog(), text, deep: deep)) }
            group.addTask { (.migu, await Self.searchDeep(MiguMusicCatalog(), text, deep: deep)) }
            group.addTask { (.kuwo, await Self.searchDeep(KuwoMusicCatalog(), text, deep: deep)) }
            for catalog in extCatalogs {
                group.addTask { (.ext, await Self.searchDeep(catalog, text, deep: deep)) }
            }
            var collected: [(MusicPlatform, Result<[PlaylistTrack], Error>)] = []
            for await item in group { collected.append(item) }
            return collected
        }
        var mergedLists: [[PlaylistTrack]] = []
        var failed: [MusicPlatform] = []
        var details: [MusicPlatform: String] = [:]
        for platform in [MusicPlatform.qq, .netease, .migu, .kuwo] {
            if let entry = perPlatform.first(where: { $0.0 == platform }) {
                switch entry.1 {
                case .success(let tracks):
                    mergedLists.append(tracks)
                case .failure(let error):
                    failed.append(platform)
                    details[platform] = error.localizedDescription
                }
            } else {
                failed.append(platform)
            }
        }
        // The extension results, pulled out of the per-platform
        // table in typed steps: the one-line filter + compactMap
        // chain (and the `contains` closure below it) was too
        // much for the type-checker in a single expression.
        var extResults: [[PlaylistTrack]] = []
        var extFailed = false
        for entry in perPlatform where entry.0 == MusicPlatform.ext {
            switch entry.1 {
            case .success(let tracks):
                extResults.append(tracks)
            case .failure(let error):
                extFailed = true
                details[.ext] = error.localizedDescription
            }
        }
        if !extResults.isEmpty {
            mergedLists.append(contentsOf: extResults)
        } else if !extCatalogs.isEmpty, extFailed {
            failed.append(.ext)
        }
        let merged = SourcedSearch.merge(mergedLists, query: text)
        results = merged
        // Land YouTube with the catalogs (1.0.139): it used to wait
        // for collections + Apple below, so its section appeared
        // late (or never, if those hung).
        youtubeTracks = await youtube
        failures = failed
        failureDetails = details
        // A catalog that failed this search is recorded in the
        // health store (Phase 4): the failure is a network-level
        // one (it never counts toward a cooldown), but the
        // settings health row shows the platform as down with
        // the check time.
        for platform in failed {
            try? await viewModel.healthStore.recordFailure(
                "catalog:\(platform.rawValue)", error: .network("search failed"))
        }
        // Collections (albums + playlists, QQ + NetEase) and Apple
        // metadata (songs + albums) run in parallel with the songs
        // above and land in their own sections. Each is
        // best-effort: a failure leaves its section empty, never
        // blocks the songs. Yingxia's iOS search shows every
        // result — the 36/24 caps are the Mac/TV "top" layout
        // (`MusicMacBrowse.swift:30,44,54`), so there is no cap
        // here.
        async let albumLists = withTaskGroup(of: [MusicCollection].self) { group in
            for source in [QQMusicCatalog(), NeteaseMusicCatalog()] as [any MusicCollectionSource] {
                group.addTask { (try? await source.searchCollections(text, kind: .album, page: 1)) ?? [] }
            }
            var collected: [[MusicCollection]] = []
            for await items in group { collected.append(items) }
            return collected
        }
        async let playlistLists = withTaskGroup(of: [MusicCollection].self) { group in
            for source in [QQMusicCatalog(), NeteaseMusicCatalog()] as [any MusicCollectionSource] {
                group.addTask { (try? await source.searchCollections(text, kind: .playlist, page: 1)) ?? [] }
            }
            var collected: [[MusicCollection]] = []
            for await items in group { collected.append(items) }
            return collected
        }
        let apple = AppleMusicCatalog()
        async let appleSongs = (try? await apple.searchSongs(text)) ?? []
        async let appleAlbums = (try? await apple.searchAlbums(text)) ?? []
        let ranked = MusicCollections.rank(
            (await albumLists).flatMap { $0 } + (await playlistLists).flatMap { $0 }, query: text)
        collections = ranked
        self.appleSongs = await appleSongs
        self.appleAlbums = await appleAlbums
    }

    /// An Apple song row opens its album page (metadata only):
    /// the album record is synthesized from the song's own
    /// collection ID, title and artist.
    private func openAppleAlbum(for song: AppleMusicMetadata) {
        guard let collectionID = song.collectionID else { return }
        let album = AppleMusicMetadata(
            kind: .album,
            collectionID: collectionID,
            title: song.album ?? song.title,
            artist: song.artist,
            artworkURLString: song.artworkURLString,
            releaseDate: nil,
            genre: nil,
            trackCount: nil,
            trackNumber: nil,
            durationSeconds: nil,
            isrc: nil
        )
        appleAlbumDestination = album
    }

    // MARK: Play

    /// Play the given list as an ephemeral playlist (never
    /// saved): the player owns the queue, the shelf is untouched.
    /// Starting a song from the search results drops the software
    /// keyboard (Yingxia `playResults`, `MusicView.swift:323-329`,
    /// #3411): the field keeps its query and the results stay, so
    /// the next song is still one tap away.
    private func playTracks(_ tracks: [PlaylistTrack], from index: Int) {
        guard !tracks.isEmpty else { return }
        #if canImport(UIKit)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
        let playlist = SavedPlaylist(
            playlistId: "search-\(UUID().uuidString)",
            title: query.trimmingCharacters(in: .whitespacesAndNewlines),
            sourceInput: "",
            isComplete: true,
            tracks: tracks,
            source: tracks.first?.source
        )
        viewModel.player.play(playlist: playlist, at: index)
    }

    /// The all-catalogs-failed state: Yingxia `ErrorState` (`StateViews.swift:210-243`)
    /// over `StateMessage` (`:48-145`): the problem-tone disc, the title, the summarized
    /// message, a Retry button, and the per-platform details behind "Show details". The
    /// disc, title, message and button are the local `emptyState`'s problem form, so this
    /// page keeps one look; only the details disclosure is new. The details render as
    /// monospaced caption text in a glass box, up to 180pt tall, as Yingxia's does
    /// (`StateViews.swift:131-140`).
    private func searchErrorState() -> some View {
        let raw = failures.sorted { $0.rawValue < $1.rawValue }
            .map { "\(L.platformName($0)): \(failureDetails[$0] ?? L.string("search.failedMessage"))" }
            .joined(separator: "\n")
        let shown = Self.summarizeFailure(raw, fallback: L.string("search.failedMessage"))
        let amber = viewModel.settingsStore.settings.themeAmber
        return VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 76 * 0.4, weight: .semibold))
                .foregroundStyle(Color(light: Color(red: 0.88, green: 0.38, blue: 0.14), dark: amber))
                .frame(width: 76, height: 76)
                .glassSurface(.regular.tint(amber.opacity(0.08)), in: Circle())
                .accessibilityHidden(true)
                .padding(.bottom, 6)
            VStack(spacing: 6) {
                Text(L.string("search.failed"))
                    .font(.system(size: 20, weight: .semibold))
                Text(shown.message)
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 420)
            Button { Task { await runSearch() } } label: {
                Label(L.string("search.retry"), systemImage: "arrow.clockwise").padding(.horizontal, 12)
            }
            .buttonStyle(GlassButtonStyle())
            .padding(.top, 6)
            .disabled(isSearching)
            if !shown.details.isEmpty {
                VStack(spacing: 12) {
                    Button { withAnimation(.smooth(duration: 0.25)) { showsFailureDetails.toggle() } } label: {
                        HStack(spacing: 6) {
                            Text(L.string(showsFailureDetails ? "search.hideDetails" : "search.showDetails"))
                            Image(systemName: "chevron.down").font(.caption2.weight(.bold)).rotationEffect(.degrees(showsFailureDetails ? 180 : 0))
                        }
                        .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .glassSurface(.regular.interactive(), in: Capsule()).contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    if showsFailureDetails {
                        ScrollView {
                            Text(shown.details).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                                .padding(16)
                        }
                        .frame(maxHeight: 180)
                        .glassSurface(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .frame(maxWidth: 560)
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .padding(.horizontal, 16)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    /// Yingxia `ErrorPresentation.summarize` (`ErrorPresentation.swift:18-32`): a concise
    /// specific reason goes on the card; multi-line or oversized text stays behind "Show
    /// details". A single line of 220 characters or fewer IS the message, with no details;
    /// otherwise the card shows the first line (truncated to 219 + "…") and the full text
    /// is the details.
    private static func summarizeFailure(_ raw: String, fallback: String) -> (message: String, details: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (fallback, "") }
        let lines = trimmed.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let first = lines.first else { return (fallback, "") }
        if lines.count == 1, first.count <= 220 {
            return (first, "")
        }
        let summary = first.count > 220 ? String(first.prefix(219)) + "…" : first
        return (summary, trimmed)
    }

    // MARK: Rows

    /// Yingxia `MusicCollectionRow` (`MusicView.swift:820`): HStack
    /// gap 14, 48pt art, VStack spacing 3, title `.headline`,
    /// subtitle `.subheadline` secondary (subtitle · N songs ·
    /// year · platform, `MusicCollectionView.details`,
    /// `MusicView.swift:1022-1025`), chevron `.subheadline` semibold
    /// tertiary, row `.padding(.vertical, 6)`.
    private func collectionRow(_ collection: MusicCollection) -> some View {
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
                Image(systemName: collection.kind == .album ? "square.stack" : "music.note.list")
                    .frame(width: 48, height: 48)
                    .background(Color.secondary.opacity(0.2))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(collection.title)
                    .font(.headline)
                    .lineLimit(1)
                Text(collectionDetailsText(collection))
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

    /// Yingxia `MusicCollectionView.details` (`MusicView.swift:1022-1025`):
    /// subtitle · "%lld songs" · year · platform, joined " · ".
    private func collectionDetailsText(_ collection: MusicCollection) -> String {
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

    /// Yingxia `MusicCollectionRow`'s menu (`MusicView.swift:843-846`):
    /// the Like toggle.
    @ViewBuilder
    private func collectionRowMenu(_ collection: MusicCollection) -> some View {
        Button {
            Task { await viewModel.toggleLike(collection: collection) }
        } label: {
            Label(
                L.string(viewModel.isLikedSync(collection: collection) ? "favorites.unlike" : "favorites.like"),
                systemImage: viewModel.isLikedSync(collection: collection) ? "heart.slash" : "heart")
        }
    }

    /// An Apple Music metadata row: title, artist, album and (for
    /// songs) duration. The footer of its section says these are
    /// metadata only.
    private func appleRow(_ metadata: AppleMusicMetadata) -> some View {
        HStack(spacing: 12) {
            if let cover = metadata.artworkURL {
                AsyncImage(url: cover) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.secondary.opacity(0.2)
                }
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                Image(systemName: metadata.kind == .album ? "square.stack" : "music.note")
                    .frame(width: 48, height: 48)
                    .background(Color.secondary.opacity(0.2))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(metadata.title)
                    .font(.subheadline)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if let artist = metadata.artist {
                        Text(artist)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let album = metadata.album, metadata.kind == .song {
                        Text(album)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            Spacer()
            if let duration = metadata.durationSeconds {
                Text(formatTrackDuration(duration))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        // (1.0.47) 6pt above and below, like every other result
        // row on this page (`collectionRow`, Yingxia
        // `MusicCollectionRow`, `MusicView.swift:820-852`): this
        // row had no vertical padding, so Apple rows stacked 2pt
        // apart. Apple is an intentional iTunes substitute with no
        // Yingxia source, so the 6pt follows this page's own
        // collection rows.
        .padding(.vertical, 6)
    }
}

// MARK: - Song row (spec §5, shared by search / collection / artist / favorites)
//
// 48pt cover (or a track number on collection pages), title,
// "artist · album" subtitle, version tag pills, the current track
// in the theme accent with a waveform mark, a 13pt filled rose
// heart before the duration when the track is liked, and a
// monospaced duration on the right.

struct MusicTrackRow: View {
    let track: PlaylistTrack
    let viewModel: AlohaViewModel
    /// When set, the row shows this track number instead of the
    /// cover (collection pages).
    var index: Int? = nil
    /// Off when a heart beside the row removes the favorite, so
    /// the row does not show a second heart (Yingxia
    /// `MusicTrackRow.showsFavoriteMark`, `MusicView.swift:474`
    /// at the official release 36053c0).
    var showsFavoriteMark: Bool = true
    /// The download-state slot is on: the row is a saved file —
    /// Yingxia `MusicTrackRow` (`MusicView.swift:503-508`): a slot
    /// `DownloadState.size × 1.2` wide on every row with a library
    /// record. Only the cached pages pass it; other pages leave it
    /// off so their passed layout does not move.
    var downloadedMark: Bool = false
    /// The saved cover file, when the row is a cached song —
    /// Yingxia `PosterLoader` (`App/GlassKit.swift:1471`): saved
    /// songs keep their covers. With no saved file the cover is
    /// exactly today's remote `AsyncImage`.
    var localCoverURL: URL? = nil
    /// The list's edit mode (1.0.93) — Yingxia `MusicTrackRow.picker`
    /// (`App/MusicView.swift:565-567`, HEAD 1e1ac37): while it is on,
    /// a tap picks the song instead of playing it. Only the cached
    /// page passes one; other pages leave it nil and do not change.
    var picker: MusicSongPicker? = nil
    /// The list's songs, for what a picked row's long press does to
    /// all the picked ones on Apple TV — Yingxia
    /// `MusicTrackRow.pickable` (`App/MusicView.swift:568-569`, HEAD
    /// 1e1ac37). Unused on iOS (Yingxia only reads it in its tvOS
    /// context-menu branch); passed alongside `picker` for the
    /// struct's shape.
    var pickable: [PlaylistTrack] = []
    /// What a tap does (1.0.98) — Yingxia `MusicTrackRow.action`
    /// (`App/MusicView.swift:587-590`, HEAD 1e1ac37): when set, the row is a Button that
    /// picks while the edit mode is on and runs this otherwise. Only the search page
    /// passes one; every other caller leaves it nil and keeps its own tap handling, so
    /// their rows do not change.
    var action: (() -> Void)? = nil
    /// The long-press menu's items (1.0.132) — Yingxia
    /// `MusicTrackRow.menu` (`App/MusicView.swift:649-667`, HEAD
    /// 5b02de4) lives inside the row and its `.contextMenu`
    /// (`:637-646`) hangs on the row's Button, heart outside the
    /// source rect (`:580-584`); the system then anchors the
    /// menu to the Button and opens it below the row when there
    /// is room, above when there is not — the same placement
    /// Yingxia gets. Aloha's pages used to hang `.contextMenu`
    /// outside the whole row (heart and padding inside the
    /// source rect, plain view + tap gesture on the cached
    /// page), so the anchor differed from Yingxia's. Callers
    /// that pass `action` now pass their menu here; while
    /// picking the menu stays shut, as Yingxia's iOS picking
    /// branch is empty (`:638-642`).
    var menuContent: AnyView? = nil
    /// (1.0.45) Plain `let`: the player is `@Observable` now, so reads in `body` track without
    /// `@ObservedObject` (and the explicit `ObservedObject` wrapper in `init` is gone).
    private let player: PlayerViewModel

    init(track: PlaylistTrack, viewModel: AlohaViewModel, index: Int? = nil, showsFavoriteMark: Bool = true,
         downloadedMark: Bool = false, localCoverURL: URL? = nil,
         picker: MusicSongPicker? = nil, pickable: [PlaylistTrack] = [],
         menuContent: AnyView? = nil,
         action: (() -> Void)? = nil) {
        self.track = track
        self.viewModel = viewModel
        self.index = index
        self.showsFavoriteMark = showsFavoriteMark
        self.downloadedMark = downloadedMark
        self.localCoverURL = localCoverURL
        self.picker = picker
        self.pickable = pickable
        self.menuContent = menuContent
        self.action = action
        self.player = viewModel.player
    }

    /// Whether the list is in its edit mode (1.0.93) — Yingxia
    /// `MusicTrackRow` (`App/MusicView.swift:578`): `let picking =
    /// picker?.active == true`.
    private var picking: Bool { picker?.active == true }

    private var isCurrent: Bool {
        player.currentTrack?.videoId == track.videoId
    }

    /// Yingxia `MusicTrackRow` (`MusicView.swift:570`): the subtitle is artist + album joined with " · "
    /// on unnumbered rows, artist only on numbered rows (the album is the number's column). A blank
    /// artist and no album read as no subtitle instead of an empty line. (1.0.40: the old comment
    /// claimed Yingxia never shows the album — the source says the opposite.)
    private var subtitleText: String? {
        let parts = [track.displayArtist, index == nil ? track.album : nil]
            .compactMap { $0 }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " · ")
    }

    /// Version pills (Yingxia `MusicTrackRow`,
    /// `MusicView.swift:500`): every tag, sorted — no cap. The
    /// pill shows the version kind's localized name ("翻唱",
    /// "其他版本"), never the matched word: a bracketed "男声版"
    /// is a cover, a bracketed "粤语男声" is an unnamed version,
    /// and a bare "男声" in the title ("追光者粤语男声") is no
    /// version at all, so it shows nothing (Yingxia
    /// `MusicMatching.tags(in:)` + `MusicVersionTag.name`,
    /// `MusicMatching.swift:63-77`, `MusicModels.swift:33-44`).
    /// The old pills showed the matcher's raw words ("男声",
    /// "DJ", "钢琴版") on every row whose title contained one
    /// anywhere — the scanner took the whole title as a version
    /// part whenever there was no dash in it.
    private var versionTags: [String] {
        Self.versionTagLabels(for: track.title)
    }

    /// The version pills for a title, shared with the downloads
    /// page's hand-written rows (Yingxia `MusicTrackRow`,
    /// `MusicView.swift:500`): the same sorted kinds, as
    /// localized names.
    internal static func versionTagLabels(for title: String) -> [String] {
        versionTagLabels(for: MusicVersionTag.displayKinds(in: title))
    }

    /// The version pills for a track's tags (G7, Yingxia
    /// `MusicImportChoiceView.choice`, `MusicPlaylistImportView.swift:535`):
    /// the same kinds, as localized names.
    internal static func versionTagLabels(for tags: [MusicVersionTagKind]) -> [String] {
        tags.map { displayVersionTag($0) }
    }

    /// A version kind's localized name (Yingxia
    /// `MusicVersionTag.name`, `MusicModels.swift:33-44`): the
    /// same words the filter's version menu would use, so the
    /// pills read in the UI language instead of hardcoded
    /// Chinese.
    private static func displayVersionTag(_ kind: MusicVersionTagKind) -> String {
        switch kind {
        case .live: return L.string("search.filter.version.live")
        case .instrumental: return L.string("search.filter.version.instrumental")
        case .remix: return L.string("search.filter.version.remix")
        case .cover: return L.string("search.filter.version.cover")
        case .rerecorded: return L.string("search.filter.version.rerecorded")
        case .acoustic: return L.string("search.filter.version.acoustic")
        case .demo: return L.string("search.filter.version.demo")
        case .alternate: return L.string("search.filter.version.alternate")
        }
    }

    /// Yingxia `MusicTrackRow` (`MusicView.swift:470` at the
    /// official release 36053c0): HStack gap 14, 48pt art (or a number
    /// `.subheadline` monospacedDigit secondary in an art×0.6 column), VStack spacing 3, title
    /// `.headline` (theme accent when current), subtitle `.subheadline` secondary, tags as `Pill`s
    /// after the spacer, activity mark 24×24, duration `.subheadline` monospaced with a hidden
    /// "00:00" for a steady column. (1.0.93) The heart is the tappable `MusicRowHeart` after the
    /// duration (17pt, hollow when unliked) — Yingxia HEAD `MusicTrackRow.body`
    /// (`App/MusicView.swift:580-584`): an outer `HStack(spacing: 4)` of the row and the heart,
    /// off while picking and off where the list draws its own heart (`showsFavoriteMark` false).
    /// The 36053c0 row's inner 13pt filled heart (only when liked, `MusicView.swift:508-512`) is
    /// gone on iOS in HEAD — only its tvOS branch keeps it — so this row has no inner heart
    /// anymore. (1.0.59 had reverted the tappable heart that 1.0.54 took from the unreleased
    /// 44a7eac; Jack's installed Yingxia has it, and he asked for it back 2026-12-10 05:14 HST.)
    /// Row `.padding(.vertical, 6)` (10 when numbered). (1.0.43: the heart
    /// was 24pt, the tags were capped at two, and the liked page's heart sat inside the row instead of
    /// beside it.) (1.0.92: the download-state slot is `downloadedMark` — on for cached rows, whose
    /// records are always completed; the cover is `SavedCoverImage`, the saved file first when
    /// `localCoverURL` is set, else exactly the old remote `AsyncImage`.)
    /// Yingxia `MusicTrackRow.row` (`App/MusicView.swift:587-590`, HEAD 1e1ac37): the row
    /// itself is a Button — a tap picks while the edit mode is on, and runs `action`
    /// otherwise — so it reads as a button to VoiceOver and gives tap feedback. Only
    /// callers that pass `action` get the Button; the rest keep the plain row, so their
    /// own tap handling does not change. The heart stays outside the Button, beside it
    /// (`MusicView.swift:580-584`), so it stays tappable without triggering the row.
    var body: some View {
        HStack(spacing: 4) {
            if let action {
                Button {
                    if picking, let picker { picker.toggle(track) } else { action() }
                } label: {
                    rowContent
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // Yingxia `MusicTrackRow.row` (`App/MusicView.swift:637-646`,
                // HEAD 5b02de4): the context menu hangs on the row's Button.
                .contextMenu {
                    if !picking {
                        menuContent
                    }
                }
                .accessibilityLabel(Text([track.title, track.displayArtist].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")))
                .accessibilityAddTraits(picking && picker?.contains(track) == true ? .isSelected : [])
            } else {
                rowContent
            }
            // (1.0.93) The heart at the row's end — Yingxia `MusicTrackRow.body`
            // (`App/MusicView.swift:582`, HEAD 1e1ac37): `if showsFavoriteMark, !picking {
            // MusicRowHeart(track: track) }`. It is in the shared row, so every list using
            // this row gets it, as in Yingxia HEAD ("in charts, search results and every
            // list", `MusicRowHeart` doc, `:671-672`); only the liked page passes
            // `showsFavoriteMark: false` and keeps no heart.
            if showsFavoriteMark, !picking {
                MusicRowHeart(track: track, viewModel: viewModel)
            }
        }
        .padding(.vertical, index == nil ? 6 : 10)
    }

    /// The row's content (cover/number, title, subtitle, pills, activity mark,
    /// download slot, duration), shared by the Button and plain forms above.
    private var rowContent: some View {
        HStack(spacing: 14) {
            // (1.0.93) The round check in front of the row in edit mode — Yingxia
            // `MusicTrackRow.row` (`App/MusicView.swift:596`, HEAD 1e1ac37): `if picking {
            // MusicPickMark(on: picker?.contains(track) == true) }`.
            if picking {
                MusicPickMark(on: picker?.contains(track) == true, accent: player.themeAccent)
            }
            if let index {
                Text("\(index + 1)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 48 * 0.6, alignment: .trailing)
            } else if let cover = track.coverURL {
                // (1.0.92) The saved file first when there is one
                // (`SavedCoverImage` is exactly `AsyncImage` when
                // `local` is nil, so other pages do not change).
                SavedCoverImage(remote: cover, local: localCoverURL) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.secondary.opacity(0.2)
                }
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                Image(systemName: "music.note")
                    .frame(width: 48, height: 48)
                    .background(Color.secondary.opacity(0.2))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.headline)
                    // Yingxia `MusicTrackRow`: the current track's
                    // title takes the theme accent.
                    .foregroundStyle(isCurrent ? player.themeAccent : .primary)
                    .lineLimit(1)
                if let subtitle = subtitleText {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            // Yingxia `Pill` (`GlassKit.swift:994`): `.caption` semibold, secondary tint, padding
            // 10/5, glass capsule tinted 0.15.
            ForEach(versionTags, id: \.self) { tag in
                Text(tag)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .glassSurface(.regular.tint(.secondary.opacity(0.15)), in: Capsule())
            }
            if isCurrent {
                // Yingxia `MusicActivityMark` (`MusicPlayerViews.swift:45`): busy → ProgressView, failure →
                // exclamationmark.circle in amber (`errorKey` is this player's failure), playing →
                // waveform in the theme accent with the iterative variable-color effect, paused →
                // speaker icon secondary; 24×24.
                Group {
                    if player.isResolving {
                        ProgressView()
                    } else if player.errorKey != nil {
                        Image(systemName: "exclamationmark.circle")
                            .foregroundStyle(viewModel.settingsStore.settings.themeAmber)
                    } else if player.isPlaying {
                        Image(systemName: "waveform")
                            .foregroundStyle(player.themeAccent)
                            .symbolEffect(.variableColor.iterative)
                    } else {
                        Image(systemName: "speaker.wave.2.fill")
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 24, height: 24)
            }
            // The download-state slot — Yingxia `MusicTrackRow`
            // (`App/MusicView.swift:609-614`, HEAD 1e1ac37): "A slot
            // for the download state on every row, saved or not,
            // and lengths at least as wide as "00:00", trailing:
            // the marks and the lengths each stay in a column."
            // The frame sits on the Group, so the
            // `DownloadState.size × 1.2` width is reserved even
            // when the row has no saved record. (1.0.98 G13:
            // before this the frame was inside the
            // `downloadedMark` branch, so durations shifted
            // between downloaded and non-downloaded rows.)
            Group {
                if downloadedMark {
                    DownloadState(status: .completed, fraction: 1, accent: player.themeAccent)
                }
            }
            .frame(width: DownloadState.size * 1.2)
            if let duration = track.durationSeconds {
                ZStack(alignment: .trailing) {
                    Text("00:00").hidden()
                    Text(formatTrackDuration(duration))
                }
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
    }
}

/// The heart at a song row's end (#3182, #5108): likes the song where it is listed, without
/// opening its menu. Quiet until liked, then rose — Yingxia `MusicRowHeart`
/// (`App/MusicView.swift:673-709`, HEAD 1e1ac37), iOS values: 17pt, 36pt side, 44pt high.
/// `viewModel` is passed in: Yingxia reads its `Store` from the environment; this plugin
/// passes its view model explicitly. The rose is the same value the old inner liked mark
/// used (`Color(red: 0.95, green: 0.38, blue: 0.42)`, Yingxia `Brand.rose`).
struct MusicRowHeart: View {
    let track: PlaylistTrack
    let viewModel: AlohaViewModel
    /// Whether a song not liked shows its outline; a Mac table shows it only under the pointer.
    /// (Yingxia's default is `true`; this plugin is iOS-only, so it stays on.)
    var revealed = true

    var body: some View {
        let on = viewModel.isLikedSync(track: track)
        Button { Task { await viewModel.toggleLike(track: track) } } label: {
            Image(systemName: on ? "heart.fill" : "heart")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(on ? AnyShapeStyle(Color(red: 0.95, green: 0.38, blue: 0.42)) : AnyShapeStyle(.tertiary))
                .contentTransition(.symbolEffect(.replace))
                .opacity(on || revealed ? 1 : 0)
                .frame(width: 36, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(L.string(on ? "favorites.unlike" : "favorites.like"))
        .accessibilityLabel(L.string(on ? "favorites.unlike" : "favorites.like"))
    }
}

// MARK: - Add to playlist sheet

/// Pick a saved playlist to append a track to (or make a new
/// one-track playlist from it). Dismisses on success; a failed
/// save stays open with a message. A new list asks for its name
/// at the root (`MusicPlaylistPrompt`, G5) — the sheet closes
/// first, so the root's prompt is not hidden behind it.
struct AddToPlaylistSheet: View {
    let track: PlaylistTrack
    @ObservedObject var viewModel: AlohaViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var messageKey: String?

    var body: some View {
        NavigationStack {
            List {
                Button {
                    // (1.0.99, G5) The name is asked for at the root
                    // (`MusicPlaylistPrompt`), not made up here: the
                    // sheet closes first, so the root's prompt is not
                    // hidden behind it.
                    viewModel.playlistPrompt = MusicPlaylistPrompt(.create([track], moveFrom: nil))
                    dismiss()
                } label: {
                    Label(L.string("search.newPlaylist"), systemImage: "plus")
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                ForEach(viewModel.playlists) { playlist in
                    Button {
                        Task {
                            if await viewModel.addTrack(track, to: playlist) {
                                dismiss()
                            } else {
                                messageKey = "search.saveFailed"
                            }
                        }
                    } label: {
                        HStack {
                            Text(playlist.displayTitle)
                                .lineLimit(1)
                            Spacer()
                            Text(String(format: L.string("home.tracksCount"), playlist.tracks.count))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                if let messageKey {
                    Text(L.string(messageKey))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            // The theme canvas (1.0.35, Yingxia `screenBackdrop`):
            // a plain List, so its rows stay transparent and the
            // canvas shows — the default grouped List drew opaque
            // section cards over it (Jack 2026-12-08 15:17 HST).
            // The frame is Yingxia's `screenBackdrop` itself,
            // which sizes the canvas to the whole page. (1.0.39)
            // The rows are cleared on each row, not on the List:
            // a List-level `.listRowBackground` never reaches
            // the rows (see LikedSongsView, 1.0.40).
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { ThemeBackdrop(settings: viewModel.settingsStore.settings) }
            .navigationTitle(L.string("search.choosePlaylist"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L.string("videoplayer.done")) { dismiss() }
                }
            }
        }
    }
}

// MARK: - Pushed search field (Yingxia #2443)

/// A pushed page's field, after Yingxia's `musicLikedSearch` (`MusicView.swift:1413`, #2443):
/// on iOS 26+ a pinned Liquid Glass field under the navigation bar instead of a second `.searchable`
/// drawer — pushing from the home's `.searchable` drawer (`AlohaHomeView`, `placement:
/// .navigationBarDrawer(displayMode: .always)`) to the pushed page's own `.searchable` drawer made UIKit hide
/// both bars' Liquid Glass capsules until the navigation transition finished. Below iOS 26 the system
/// drawer stays: the bug is iOS 26+ Liquid Glass only. Only the liked-songs page uses this now:
/// the search view is embedded in the home page, so it shares the home's field instead of pushing
/// with its own.
/// Calls `action` when someone starts scrolling by hand. Before iOS 18 there is no scroll phase,
/// so a drag on the scroll view stands in. (Yingxia `GlassKit.swift:308-320`, HEAD 1e1ac37.)
extension View {
    @ViewBuilder func onScrollByHand(_ action: @escaping () -> Void) -> some View {
        if #available(iOS 18, *) {
            onScrollPhaseChange { _, phase in if phase == .interacting { action() } }
        } else {
            simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { _ in action() })
        }
    }
}

/// The system search field, whose search mode ends when the page is scrolled or the keyboard hides with the field
/// empty. Left alone, tapping the field and then scrolling kept the page in search mode until Cancel: no title, no
/// back button, no swipe back, and a page that dropped frames while scrolling (#699). Applied to the page's scroll
/// view. (Yingxia `IdleEndingSearch`, `App/GlassKit.swift:32-45`, HEAD 1e1ac37.)
private struct IdleEndingSearch: ViewModifier {
    @Binding var text: String
    let prompt: String
    @State private var presented = false
    func body(content: Content) -> some View {
        content
            .searchable(text: $text, isPresented: $presented, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(prompt))
            .onScrollByHand { endIfIdle() }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in endIfIdle() }
    }
    private func endIfIdle() {
        if presented && text.isEmpty { presented = false }
    }
}

struct PushedSearchField: ViewModifier {
    @Binding var query: String
    var prompt: String

    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content
                .scrollDismissesKeyboard(.interactively)
                .safeAreaInset(edge: .top) { PinnedSearchBar(text: $query, prompt: prompt) }
        } else {
            // Below iOS 26 the search ends when idle, as Yingxia's `catalogSearchable(endsWhenIdle: true)` does
            // (`App/GlassKit.swift:11-25`, HEAD 1e1ac37 — the own pages' `musicOwnSearch` and the liked page's
            // `musicLikedSearch` both take it there, `App/MusicView.swift:1430-1437`).
            content
                .modifier(IdleEndingSearch(text: $query, prompt: prompt))
        }
    }
}

/// Pinned Liquid Glass search field for a pushed page on iOS 26+, matching the geometry of the
/// home's navigation bar drawer without attaching a competing `UISearchController` — Yingxia's
/// `MusicLikedSearchBar` (`MusicView.swift:1426`) verbatim in structure, with the page's prompt.
/// Used by the liked-songs page (Yingxia's `musicLikedSearch`,
/// `MusicView.swift:1413`). Submit only drops focus, as Yingxia's does; the page filters live
/// from the query binding.
@available(iOS 26, *)
struct PinnedSearchBar: View {
    @Binding var text: String
    var prompt: String
    @FocusState private var focused: Bool

    var body: some View {
        GlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .accessibilityHidden(true)
                    TextField(prompt, text: $text)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .focused($focused)
                        .onSubmit { focused = false }
                    if !text.isEmpty {
                        Button { text = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .frame(width: 28, height: 28)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L.string("home.clear"))
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                .glassSurface(.regular.interactive(), in: Capsule())
                .contentShape(Capsule())
                .onTapGesture { if !focused { focused = true } }
                if focused {
                    Button { focused = false } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                            .glassSurface(.regular.interactive(), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L.string("player.close"))
                    .transition(.scale(scale: 0.7).combined(with: .opacity))
                }
            }
        }
        .animation(.snappy(duration: 0.25), value: focused)
        // Yingxia `MusicLikedSearchBar` (`MusicView.swift:1426`):
        // 16pt horizontal is `Layout.gutter` on iOS
        // (`GlassKit.swift:627`), and the bar caps at
        // `Layout.maxWidth` (1240, `GlassKit.swift:661`).
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .frame(maxWidth: 1240)
        .frame(maxWidth: .infinity)
    }
}
