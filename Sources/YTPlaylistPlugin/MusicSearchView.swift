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
// `MusicSearchModel.swift:66-70`); there are no platform chips —
// and plays a result through the channel chain — the same
// `playCurrent` branch as a saved sourced playlist. The same query
// also searches albums and playlists (QQ + NetEase collections) and
// Apple Music metadata (songs/albums — metadata only, no playback).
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
    @State private var appleSongs: [AppleMusicMetadata] = []
    @State private var appleAlbums: [AppleMusicMetadata] = []
    @State private var failures: [MusicPlatform] = []
    /// Local-only filters (never re-query a platform).
    @State private var decadeFilter: Int?
    @State private var genreFilter: MusicGenre?
    @State private var languageFilter: MusicLanguage?
    @State private var isSearching = false
    @State private var hasSearched = false
    @State private var debounceTask: Task<Void, Never>?
    /// Multi-select edit mode (Yingxia `MusicSongPicker`,
    /// `MusicSongPicker.swift:8-10`): a Select button above the
    /// song rows starts it, the bar below acts on the picked
    /// songs. Ended by a new query or a kind switch, as Yingxia's
    /// `.onChange(of: search.query/kind) { picker.end() }` does
    /// (`MusicView.swift:173-174`).
    @State private var pickerActive = false
    @State private var pickedIDs: Set<String> = []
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
    /// The picked tracks the Add to Playlist sheet was opened
    /// for (captured before the picker ends on dismiss).
    @State private var sheetPickedTracks: [PlaylistTrack] = []
    @State private var showPickedPlaylistSheet = false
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
        results.filter { matchesDecade($0) && matchesGenre($0) && matchesLanguage($0) }
    }

    private var filteredAppleSongs: [AppleMusicMetadata] {
        appleSongs.filter { matchesDecade($0) && matchesGenre($0) && matchesLanguage($0) }
    }

    /// Yingxia `MusicSearchFilter.admits(collection)`
    /// (`MusicSearchFilter.swift:26-29`): albums carry only a
    /// year, and playlists none — the decade menu narrows
    /// albums, and playlists pass through untouched.
    private var filteredCollections: [MusicCollection] {
        collections.filter { $0.kind == .album ? matchesDecade($0) : true }
    }

    private var filteredAppleAlbums: [AppleMusicMetadata] {
        appleAlbums.filter { matchesDecade($0) }
    }

    /// Whether any filter is active right now.
    private var hasActiveFilters: Bool {
        decadeFilter != nil || genreFilter != nil || languageFilter != nil
    }

    /// Whether the current kind shows anything after filtering
    /// while the unfiltered lists are non-empty (the
    /// "no matching results" state).
    private var filteredOutEverything: Bool {
        guard hasActiveFilters, hasSearched, !isSearching else { return false }
        switch selectedKind {
        case .songs:
            return !results.isEmpty && filteredTracks.isEmpty && filteredAppleSongs.isEmpty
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

    /// The list the picker acts on: the shown track list for the
    /// songs and artists kinds, nothing for albums/playlists
    /// (Yingxia `content` shows Select only for `.songs` and
    /// `.artists`, `MusicView.swift:302-316`).
    private var pickerTracks: [PlaylistTrack] {
        switch selectedKind {
        case .songs: filteredTracks
        case .artists: artistTracks
        case .albums, .playlists: []
        }
    }

    /// The picked songs, in the list's order, once each (Yingxia
    /// `MusicSongPicker.picked`, `MusicSongPicker.swift:33-36`).
    private var pickedTracks: [PlaylistTrack] {
        var seen = Set<String>()
        return pickerTracks.filter { pickedIDs.contains($0.id) && seen.insert($0.id).inserted }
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

    /// Whether the current kind shows any result after filtering
    /// (Yingxia `content`, `MusicView.swift:293-297`): the
    /// per-platform notices only show with results — a search
    /// that found nothing shows the empty state instead, and a
    /// search the filters hid everything from shows the
    /// filtered-out state instead.
    private var hasVisibleResults: Bool {
        switch selectedKind {
        case .songs:
            return !filteredTracks.isEmpty || !filteredAppleSongs.isEmpty
        case .artists:
            return !artistTracks.isEmpty
        case .albums:
            return filteredCollections.contains { $0.kind == .album } || !filteredAppleAlbums.isEmpty
        case .playlists:
            return filteredCollections.contains { $0.kind == .playlist }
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
        case .songs, .artists: [.decade, .genre, .language]
        case .albums: [.decade]
        case .playlists: []
        }
    }

    private enum SearchFacet {
        case decade, genre, language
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
    /// whole field. GAP: Yingxia also offers import for a pasted
    /// multi-line list of songs ("A list of songs"); the local
    /// importer takes playlist links only, so bare multi-line
    /// text shows no suggestion.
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

    private func importServiceName(_ source: PlaylistSource) -> String {
        switch source {
        case .youtube: return "YouTube"
        case .spotify: return "Spotify"
        case .qq, .netease, .kuwo, .migu, .ext: return source.rawValue
        }
    }

    // MARK: Picker

    private func beginPicker() {
        pickedIDs = []
        pickerActive = true
    }

    private func endPicker() {
        pickerActive = false
        pickedIDs = []
    }

    private func togglePick(_ track: PlaylistTrack) {
        if pickedIDs.contains(track.id) {
            pickedIDs.remove(track.id)
        } else {
            pickedIDs.insert(track.id)
        }
    }

    /// Songs picked that left the list no longer count (Yingxia
    /// `MusicSongPicker.keep`, `MusicSongPicker.swift:38-42`).
    private func keepPicked() {
        let present = Set(pickerTracks.map(\.id))
        if !pickedIDs.isSubset(of: present) {
            pickedIDs.formIntersection(present)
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

            if hasSearched, !failures.isEmpty, !allCatalogsFailed, hasVisibleResults {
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
            if isSearching, results.isEmpty, collections.isEmpty, appleSongs.isEmpty, appleAlbums.isEmpty {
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
                } else if results.isEmpty, collections.isEmpty, appleSongs.isEmpty, appleAlbums.isEmpty {
                    if allCatalogsFailed {
                        // Every catalog failed: a failure state
                        // with a retry, not an empty state
                        // (Yingxia `ErrorState`, `MusicView.swift:282-286`).
                        // The message is Yingxia's fallback
                        // (`ErrorPresentation.summarize`, `StateViews.swift:210`);
                        // the per-platform details have no slot in
                        // the local empty-state view — gap noted.
                        Section {
                            emptyState(symbol: "exclamationmark.triangle.fill",
                                       title: L.string("search.failed"),
                                       message: L.string("search.failedMessage"),
                                       problem: true,
                                       actionTitle: L.string("search.retry"),
                                       actionSymbol: "arrow.clockwise",
                                       actionPerform: { Task { await runSearch() } },
                                       settings: viewModel.settingsStore.settings)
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
        // The picker's bar, pinned to the bottom while edit mode is
        // on (Yingxia `musicPickerBar`, `MusicSongPicker.swift:234`):
        // it stacks above the home's PlayerStrip, as Yingxia's bar
        // sits above its player bar.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if pickerActive {
                pickerBar
            }
        }
        // (1.0.54) Yingxia `musicPlayerInset`: this List carries its
        // own strip inset (gap 16 — a List has no page padding, so
        // the 16pt `pageContainer` bottom gutter lives here).
        // Applied after the picker inset, so the strip sits at the
        // very bottom with the picker bar above it.
        .alohaPlayerInset(player: viewModel.player, contentGap: 16)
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
        // `MusicSearchModel.swift:37`); a new query or a kind
        // switch ends the picker (`MusicView.swift:172-174`).
        // `initial: true` runs the same path for the keystroke
        // this view mounted on — the first keystroke debounces
        // like every other, instead of firing at once. Busy is
        // set while the pause runs, as Yingxia's `search()` sets
        // `busy = true` up front (`MusicSearchModel.swift:89`),
        // so the spinner shows during the first pause too.
        .onChange(of: query, initial: true) { _, newValue in
            debounceTask?.cancel()
            endPicker()
            let text = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                results = []
                collections = []
                appleSongs = []
                appleAlbums = []
                failures = []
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
            // A filter means nothing on another kind (its results
            // carry different fields), so switching kinds clears it.
            clearFilters()
            endPicker()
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
        .sheet(isPresented: $showPickedPlaylistSheet, onDismiss: { endPicker() }) {
            AddPickedToPlaylistSheet(tracks: sheetPickedTracks, initialName: query, viewModel: viewModel)
        }
    }

    /// The import paste sheet: this view's own copy of the home
    /// page's form (`AlohaHomeView.importSheet`) — same field, same
    /// view-model calls, same string keys. The suggestion row
    /// opens it; the suggestion pre-fills the field with the
    /// detected link. (The toolbar Import button lives on the
    /// home page and opens the home's own sheet.)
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
            .tint(Color(uiColor: .systemBlue))
            .scrollContentBackground(viewModel.settingsStore.settings.tintsChrome ? .hidden : .automatic)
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
    @ViewBuilder
    private var importSuggestionSection: some View {
        if let link = importSuggestionLink(in: query) {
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
    /// Yingxia's filters row has none. There are no platform
    /// chips: Yingxia always searches all four catalogs
    /// (`MusicSearchModel.swift:66-70`), so this row holds the
    /// filter menus only.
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
            selectButtonSection
            Section {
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
            selectButtonSection
            Section {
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

    /// "Select" above the song rows (Yingxia `content`,
    /// `MusicView.swift:302-316`): songs and artists kinds only,
    /// while the picker is off and the list is non-empty.
    /// Borderless, `.subheadline` medium, `music.select` id.
    @ViewBuilder
    private var selectButtonSection: some View {
        if !pickerActive, !pickerTracks.isEmpty {
            Section {
                HStack {
                    Spacer()
                    Button(L.string("search.select")) {
                        withAnimation(.smooth(duration: 0.2)) { beginPicker() }
                    }
                    .buttonStyle(.borderless)
                    .font(.subheadline.weight(.medium))
                    .accessibilityIdentifier("music.select")
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
    }

    /// The track rows of a search kind, with the picker's check
    /// mark in front while edit mode is on (Yingxia
    /// `MusicTrackRow.row(picking:)`, `MusicView.swift:570-614`):
    /// a tap picks the song instead of playing it, and the
    /// long-press menu stays off while picking
    /// (`MusicView.swift:619-625` shows the menu only when not
    /// picking, on iOS).
    @ViewBuilder
    private func searchTrackRows(_ tracks: [PlaylistTrack]) -> some View {
        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
            HStack(spacing: 14) {
                if pickerActive {
                    pickMark(for: track)
                }
                MusicTrackRow(track: track, viewModel: viewModel, showsFavoriteMark: !pickerActive)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if pickerActive {
                    togglePick(track)
                } else {
                    playTracks(tracks, from: index)
                }
            }
            .contextMenu {
                if !pickerActive {
                    searchTrackMenu(track, in: tracks, index: index)
                }
            }
        }
    }

    /// The round check in front of a row in edit mode (Yingxia
    /// `MusicPickMark`, `MusicSongPicker.swift:52-62`): 22pt, the
    /// theme accent when picked, tertiary when not.
    private func pickMark(for track: PlaylistTrack) -> some View {
        Image(systemName: pickedIDs.contains(track.id) ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 22, weight: .regular))
            .foregroundStyle(pickedIDs.contains(track.id) ? AnyShapeStyle(viewModel.player.themeAccent) : AnyShapeStyle(.tertiary))
            .contentTransition(.symbolEffect(.replace))
            .accessibilityHidden(true)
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
    /// outnumbers any other. Local helpers stand in for Yingxia's:
    /// `MusicMatching.normalize` strips version segments like
    /// `baseTitle`, `MusicVersionTag.tags(in:)` for the title's
    /// tags and `tags(inQuery:)` for the query's
    /// (`MusicMatching.swift:63-79`), `durationSeconds` with the
    /// `max(3 s, 2%)` tolerance (`MusicMatching.swift:91`). GAP: no `coreQuery` port — a
    /// bare version word in the query ("晴天 live") is not
    /// stripped, so the title check fails where Yingxia's would
    /// pass; that matches the local `rank`/`isDirectHit`
    /// behaviour.
    private func directHitTrack(query: String) -> PlaylistTrack? {
        let ranked = filteredTracks
        guard let top = ranked.first else { return nil }
        let wanted = MusicVersionTag.tags(inQuery: query)
        guard MusicVersionTag.tags(in: top.title) == wanted else { return nil }
        let title = MusicMatching.normalize(top.title)
        let core = MusicMatching.normalize(query)
        guard !title.isEmpty, !core.isEmpty else { return nil }
        let artists = MusicMatching.artistSet(top.artist)
        let namesArtist = core != title && core.contains(title) && artists.contains { core.contains($0) }
            && core.count <= title.count + (artists.map(\.count).max() ?? 0) + 2
        guard core == title || namesArtist else { return nil }
        // A title that is the whole query is no clear hit while
        // another result's title starts or ends the query: the
        // query may be title plus artist.
        if core == title, ranked.contains(where: { other in
            let shorter = MusicMatching.normalize(other.title)
            return !shorter.isEmpty && shorter != title && (core.hasPrefix(shorter) || core.hasSuffix(shorter))
        }) { return nil }
        let peers = ranked.filter {
            MusicMatching.normalize($0.title) == title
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
    /// still returns page 1; a failed page 1 returns nil.
    private static func searchDeep<C: MusicCatalogSource>(_ catalog: C, _ query: String, deep: Bool) async -> [PlaylistTrack]? {
        guard let first = try? await catalog.search(query, page: 1) else { return nil }
        guard deep, let second = try? await catalog.search(query, page: 2) else { return first }
        return first + second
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
        let deep = hasActiveFilters || selectedKind == .artists
        let perPlatform = await withTaskGroup(of: (MusicPlatform, [PlaylistTrack]?).self) { group in
            group.addTask { (.qq, try? await Self.searchDeep(QQMusicCatalog(), text, deep: deep)) }
            group.addTask { (.netease, try? await Self.searchDeep(NeteaseMusicCatalog(), text, deep: deep)) }
            group.addTask { (.migu, try? await Self.searchDeep(MiguMusicCatalog(), text, deep: deep)) }
            group.addTask { (.kuwo, try? await Self.searchDeep(KuwoMusicCatalog(), text, deep: deep)) }
            for catalog in extCatalogs {
                group.addTask { (.ext, try? await Self.searchDeep(catalog, text, deep: deep)) }
            }
            var collected: [(MusicPlatform, [PlaylistTrack]?)] = []
            for await item in group { collected.append(item) }
            return collected
        }
        var mergedLists: [[PlaylistTrack]] = []
        var failed: [MusicPlatform] = []
        for platform in [MusicPlatform.qq, .netease, .migu, .kuwo] {
            if let tracks = perPlatform.first(where: { $0.0 == platform })?.1 {
                mergedLists.append(tracks)
            } else {
                failed.append(platform)
            }
        }
        // The extension results, pulled out of the per-platform
        // table in typed steps: the one-line filter + compactMap
        // chain (and the `contains` closure below it) was too
        // much for the type-checker in a single expression.
        let extEntries: [(MusicPlatform, [PlaylistTrack]?)] = perPlatform.filter { entry in
            entry.0 == MusicPlatform.ext
        }
        let extResults: [[PlaylistTrack]] = extEntries.compactMap { entry in entry.1 }
        let extFailed: Bool = perPlatform.contains { entry in
            entry.0 == MusicPlatform.ext && entry.1 == nil
        }
        if !extResults.isEmpty {
            mergedLists.append(contentsOf: extResults)
        } else if !extCatalogs.isEmpty, extFailed {
            failed.append(.ext)
        }
        let merged = SourcedSearch.merge(mergedLists, query: text)
        results = merged
        failures = failed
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
        if pickerActive {
            keepPicked()
        }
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

    // MARK: Picker bar

    /// The bar the list shows in edit mode (Yingxia
    /// `MusicPickerBar`, `MusicSongPicker.swift:151-227`, iOS
    /// branch): how many are picked, Select All, Done, and the
    /// actions — pinned to the bottom of the page by
    /// `musicPickerBar` (`MusicSongPicker.swift:234-252`).
    private var pickerBar: some View {
        let picked = pickedTracks
        let shown = pickerTracks
        let all = !picked.isEmpty && picked.count == Set(shown.map(\.id)).count
        return VStack(spacing: 6) {
            HStack(spacing: 12) {
                Button(all ? L.string("search.deselectAll") : L.string("search.selectAll")) {
                    if all {
                        pickedIDs = []
                    } else {
                        pickedIDs = Set(shown.map(\.id))
                    }
                }
                .buttonStyle(.plain)
                Spacer(minLength: 8)
                Text(String(format: L.string("search.selectedCount"), picked.count))
                    .font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(1)
                Spacer(minLength: 8)
                Button(L.string("videoplayer.done")) {
                    withAnimation(.smooth(duration: 0.2)) { endPicker() }
                }
                .buttonStyle(.plain)
                .fontWeight(.semibold)
                .accessibilityIdentifier("music.select.done")
            }
            .font(.subheadline)
            .frame(height: 30)
            HStack(spacing: 0) {
                pickerActions
                    .labelStyle(PickerActionLabelStyle())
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

    /// What can be done with the picked songs (Yingxia
    /// `MusicPickerActions`, `MusicSongPicker.swift:70-145`,
    /// `.list` context): Add to Playlist, Add to Up Next, Like —
    /// Remove is nothing for a search list — and a More menu with
    /// Play Next and Download. Every action ends edit mode, as
    /// Yingxia's do.
    @ViewBuilder
    private var pickerActions: some View {
        let picked = pickedTracks
        let none = picked.isEmpty
        let allLiked = !picked.isEmpty && picked.allSatisfy { viewModel.isLikedSync(track: $0) }
        Button {
            sheetPickedTracks = picked
            showPickedPlaylistSheet = true
        } label: {
            Label(L.string("search.addToPlaylist"), systemImage: "text.badge.plus")
        }
        .disabled(none)
        Button {
            viewModel.player.enqueue(tracks: picked)
            endPicker()
        } label: {
            Label(L.string("search.enqueue"), systemImage: "text.line.last.and.arrowtriangle.forward")
        }
        .disabled(none)
        Button {
            Task {
                // Yingxia's picker Like (`MusicPickerActions.like`,
                // `MusicSongPicker.swift:121-130`): Unlike when
                // every picked song is liked already, else Like
                // them all. The view model only toggles one track,
                // so Like skips the ones already liked, Unlike
                // toggles every one.
                for track in picked where allLiked || !viewModel.isLikedSync(track: track) {
                    await viewModel.toggleLike(track: track)
                }
            }
            endPicker()
        } label: {
            Label(
                L.string(allLiked ? "favorites.unlike" : "favorites.like"),
                systemImage: allLiked ? "heart.slash" : "heart")
        }
        .disabled(none)
        Menu {
            Button {
                // `playNext` inserts one track after the current
                // one, so reversed order keeps the picked order.
                for track in picked.reversed() {
                    viewModel.player.playNext(track: track)
                }
                endPicker()
            } label: {
                Label(L.string("search.playNext"), systemImage: "text.line.first.and.arrowtriangle.forward")
            }
            Button {
                Task {
                    for track in picked {
                        await viewModel.player.download(track: track)
                    }
                }
                endPicker()
            } label: {
                Label(L.string("search.download"), systemImage: "arrow.down.to.line")
            }
        } label: {
            Label(L.string("player.more"), systemImage: "ellipsis.circle")
        }
        .disabled(none)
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

/// An action in the picker's bar: its symbol over a short name,
/// each taking an equal share of the width (Yingxia
/// `MusicPickerLabelStyle`, `MusicSongPicker.swift:229-240`).
private struct PickerActionLabelStyle: LabelStyle {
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

// MARK: - Song row (spec §5, shared by search / collection / artist / favorites)
//
// 48pt cover (or a track number on collection pages), title,
// "artist · album" subtitle, version tag pills, the current track
// in the theme accent with a waveform mark, and a monospaced duration on the
// right. Favorites rows add a heart button beside the row.

struct MusicTrackRow: View {
    let track: PlaylistTrack
    let viewModel: AlohaViewModel
    /// When set, the row shows this track number instead of the
    /// cover (collection pages).
    var index: Int? = nil
    /// Off when a heart beside the row removes the favorite, so
    /// the row does not show a second heart (Yingxia
    /// `MusicTrackRow.showsFavoriteMark`, `MusicView.swift:545`).
    var showsFavoriteMark: Bool = true
    /// (1.0.45) Plain `let`: the player is `@Observable` now, so reads in `body` track without
    /// `@ObservedObject` (and the explicit `ObservedObject` wrapper in `init` is gone).
    private let player: PlayerViewModel

    init(track: PlaylistTrack, viewModel: AlohaViewModel, index: Int? = nil, showsFavoriteMark: Bool = true) {
        self.track = track
        self.viewModel = viewModel
        self.index = index
        self.showsFavoriteMark = showsFavoriteMark
        self.player = viewModel.player
    }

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
    /// `MusicView.swift:590`): every tag, sorted — no cap. The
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
        MusicVersionTag.displayKinds(in: track.title).map { Self.displayVersionTag($0) }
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

    /// Yingxia `MusicTrackRow` (`MusicView.swift:570`): HStack gap 14, 48pt art (or a number
    /// `.subheadline` monospacedDigit secondary in an art×0.6 column), VStack spacing 3, title
    /// `.headline` (theme accent when current), subtitle `.subheadline` secondary, tags as `Pill`s
    /// after the spacer, activity mark 24×24, duration `.subheadline` monospaced with a hidden "00:00"
    /// for a steady column, then the heart beside the row (`MusicRowHeart`, `MusicView.swift:659-690`:
    /// 17pt medium, filled rose when liked, outline tertiary when not, 36pt wide, one tap to like).
    /// Row `.padding(.vertical, 6)` (10 when numbered). (1.0.43: the heart was 24pt, the tags were
    /// capped at two, and the liked page's heart sat inside the row instead of beside it. The
    /// download-state slot has no port: this plugin's store holds finished files only,
    /// with no per-track in-progress state — see the 1.0.40 gap note in VERIFICATION.md.)
    var body: some View {
        HStack(spacing: 14) {
            if let index {
                Text("\(index + 1)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 48 * 0.6, alignment: .trailing)
            } else if let cover = track.coverURL {
                AsyncImage(url: cover) { image in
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
            if let duration = track.durationSeconds {
                ZStack(alignment: .trailing) {
                    Text("00:00").hidden()
                    Text(formatTrackDuration(duration))
                }
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            if showsFavoriteMark {
                // Yingxia `MusicRowHeart` (`MusicView.swift:659-690`):
                // the heart sits beside the row, after the
                // duration — a filled rose heart when liked, an
                // outline tertiary heart when not — 17pt medium
                // in a 36pt-wide, 44pt-high slot, and one tap
                // likes the song (#3182, #5108). The old row
                // showed only a 13pt filled heart, before the
                // duration, and only when liked.
                Button {
                    Task { await viewModel.toggleLike(track: track) }
                } label: {
                    Image(systemName: viewModel.isLikedSync(track: track) ? "heart.fill" : "heart")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(viewModel.isLikedSync(track: track) ? Color(red: 0.95, green: 0.38, blue: 0.42) : .secondary)
                        .frame(width: 36, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L.string(viewModel.isLikedSync(track: track) ? "favorites.unlike" : "favorites.like"))
                .accessibilityIdentifier("music.row.heart")
            }
        }
        .padding(.vertical, index == nil ? 6 : 10)
    }
}

// MARK: - Add to playlist sheet

/// Pick a saved playlist to append a track to (or make a new
/// one-track playlist from it). Dismisses on success; a failed
/// save stays open with a message.
struct AddToPlaylistSheet: View {
    let track: PlaylistTrack
    @ObservedObject var viewModel: AlohaViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var messageKey: String?

    var body: some View {
        NavigationStack {
            List {
                Button {
                    Task {
                        if await viewModel.saveSourcedPlaylist(title: track.title, tracks: [track]) {
                            dismiss()
                        } else {
                            messageKey = "search.saveFailed"
                        }
                    }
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

/// Pick a saved playlist to append the picked tracks to (or make
/// a new playlist holding them): the picker's Add to Playlist
/// (Yingxia `MusicPlaylistMenu`, `MusicPlaylistViews.swift:38-71`).
/// "New Playlist…" asks for a name (#3551) — the field is
/// prefilled with the search query, as the old save row above the
/// results did. Dismisses on success; a failed save stays open
/// with a message.
struct AddPickedToPlaylistSheet: View {
    let tracks: [PlaylistTrack]
    let initialName: String
    @ObservedObject var viewModel: AlohaViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var messageKey: String?

    init(tracks: [PlaylistTrack], initialName: String, viewModel: AlohaViewModel) {
        self.tracks = tracks
        self.initialName = initialName
        self.viewModel = viewModel
        _name = State(initialValue: initialName.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var body: some View {
        NavigationStack {
            List {
                HStack {
                    TextField(L.string("search.playlistTitle"), text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button(L.string("search.newPlaylist")) {
                        Task {
                            let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !title.isEmpty else { return }
                            if await viewModel.saveSourcedPlaylist(title: title, tracks: tracks) {
                                dismiss()
                            } else {
                                messageKey = "search.saveFailed"
                            }
                        }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                ForEach(viewModel.playlists) { playlist in
                    Button {
                        Task {
                            var ok = true
                            for track in tracks where ok {
                                ok = await viewModel.addTrack(track, to: playlist)
                            }
                            if ok {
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
struct PushedSearchField: ViewModifier {
    @Binding var query: String
    var prompt: String

    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content
                .scrollDismissesKeyboard(.interactively)
                .safeAreaInset(edge: .top) { PinnedSearchBar(text: $query, prompt: prompt) }
        } else {
            content
                .searchable(text: $query, prompt: Text(prompt))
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
