import SwiftUI
import GnoixPluginKit

// MARK: - Music search (1.0.9, Yingxia UI spec §5)
//
// Searches the four song catalogs in parallel (Yingxia's
// MusicSearchModel, adapted: one combined list, platform badges,
// per-platform failure rows) and plays a result through the
// channel chain — the same `playCurrent` branch as a saved sourced
// playlist. The same query also searches albums and playlists
// (QQ + NetEase collections), artists (NetEase + Apple Music),
// and Apple Music metadata (songs/albums — metadata only, no
// playback). Results can also be saved as a playlist into the
// 收藏歌单 shelf, where they behave like any other saved list
// (except they never auto-sync: there is no upstream list to
// re-fetch).
//
// The search field is the pinned Liquid Glass bar under the
// navigation bar on iOS 26+ (Jack-approved, Yingxia #2443) and
// the system `.searchable` drawer below; below it are the kind
// chips (songs / artists / albums / playlists), then the filter
// row (decade / genre / language menus — only the ones the
// current kind can actually filter by) and the platform chips
// that choose which catalogs to ask. Filters only narrow the
// results already fetched; they never send a new platform request.
// Submitting the search auto-plays a strong direct hit (title +
// artist matching the first result); a weak match never auto-plays.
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

/// Language filter values (detected from a title's script).
private enum SearchLanguage: String, CaseIterable {
    case chinese, other

    /// Literal keys, like SearchKind.title() above.
    func title() -> String {
        switch self {
        case .chinese: return L.string("search.filter.language.chinese")
        case .other: return L.string("search.filter.language.other")
        }
    }
}

struct MusicSearchView: View {
    @ObservedObject var viewModel: AlohaViewModel
    @State private var query = ""
    @State private var selectedKind: SearchKind = .songs
    @State private var results: [PlaylistTrack] = []
    @State private var collections: [MusicCollection] = []
    @State private var artists: [MusicArtist] = []
    @State private var appleSongs: [AppleMusicMetadata] = []
    @State private var appleAlbums: [AppleMusicMetadata] = []
    @State private var failures: [MusicPlatform] = []
    /// Which catalogs to ask (a query control, not a filter).
    @State private var selectedPlatforms: Set<MusicPlatform> = [.qq, .netease, .kuwo, .migu]
    /// Local-only filters (never re-query a platform).
    @State private var decadeFilter: Int?
    @State private var genreFilter: String?
    @State private var languageFilter: SearchLanguage?
    @State private var isSearching = false
    @State private var hasSearched = false
    @State private var debounceTask: Task<Void, Never>?
    @State private var playlistTitle = ""
    @State private var saveMessageKey: String?
    /// An Apple album pushed from an Apple song row (the song's
    /// own album, synthesized from its collection ID).
    @State private var appleAlbumDestination: AppleMusicMetadata?
    /// The album/playlist whose page is open from the search
    /// results (1.0.47): a Button + `.navigationDestination`, NOT a
    /// NavigationLink — a List draws its own disclosure chevron
    /// beside every NavigationLink row, which stacked on
    /// `collectionRow`'s hand-drawn chevron (Yingxia's
    /// `MusicCollectionRow`, `MusicView.swift:817`) as a double `>>`.
    /// Same pattern as `appleAlbumDestination` above.
    @State private var selectedCollection: MusicCollection?
    /// The track offered to "Add to playlist".
    @State private var addToPlaylistTrack: PlaylistTrack?

    init(viewModel: AlohaViewModel, initialQuery: String = "") {
        self.viewModel = viewModel
        _query = State(initialValue: initialQuery)
    }

    // MARK: Filtered results (local only)

    private var filteredTracks: [PlaylistTrack] {
        results.filter { matchesLanguage($0) }
    }

    private var filteredAppleSongs: [AppleMusicMetadata] {
        appleSongs.filter { matchesLanguage($0) }
    }

    private var filteredCollections: [MusicCollection] {
        collections.filter { matchesDecade($0) && matchesLanguage($0) }
    }

    private var filteredAppleAlbums: [AppleMusicMetadata] {
        appleAlbums.filter { matchesDecade($0) && matchesGenre($0) && matchesLanguage($0) }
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
            return false
        case .albums:
            return (collections.contains { $0.kind == .album } || !appleAlbums.isEmpty)
                && filteredCollections.filter { $0.kind == .album }.isEmpty && filteredAppleAlbums.isEmpty
        case .playlists:
            return !collections.isEmpty && filteredCollections.filter { $0.kind == .playlist }.isEmpty
        }
    }

    private func matchesDecade(_ collection: MusicCollection) -> Bool {
        guard let decade = decadeFilter else { return true }
        guard let year = collection.year, let yearValue = Int(year) else { return false }
        return yearValue / 10 * 10 == decade
    }

    private func matchesDecade(_ metadata: AppleMusicMetadata) -> Bool {
        guard let decade = decadeFilter else { return true }
        guard let year = metadata.year, let yearValue = Int(year) else { return false }
        return yearValue / 10 * 10 == decade
    }

    private func matchesGenre(_ metadata: AppleMusicMetadata) -> Bool {
        guard let genre = genreFilter else { return true }
        return metadata.genre == genre
    }

    private func matchesLanguage(_ track: PlaylistTrack) -> Bool {
        guard let language = languageFilter else { return true }
        let text = [track.title, track.artist].compactMap { $0 }.joined(separator: " ")
        return languageOf(text) == language
    }

    private func matchesLanguage(_ collection: MusicCollection) -> Bool {
        guard let language = languageFilter else { return true }
        let text = [collection.title, collection.subtitle].compactMap { $0 }.joined(separator: " ")
        return languageOf(text) == language
    }

    private func matchesLanguage(_ metadata: AppleMusicMetadata) -> Bool {
        guard let language = languageFilter else { return true }
        let text = [metadata.title, metadata.artist].compactMap { $0 }.joined(separator: " ")
        return languageOf(text) == language
    }

    /// The script of a title: CJK characters count as Chinese,
    /// anything else as other languages.
    private func languageOf(_ text: String) -> SearchLanguage {
        let hasCJK = text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
        }
        return hasCJK ? .chinese : .other
    }

    /// Decade options (newest first) from the years the current
    /// kind's results actually carry. Albums only: Yingxia's
    /// decade filter applies to albums, never to playlists
    /// (`MusicSearchFilter.admits`, `MusicSearchFilter.swift:27`).
    private var decadeOptions: [Int] {
        var years: [Int] = []
        switch selectedKind {
        case .albums:
            years += collections.filter { $0.kind == .album }.compactMap { $0.year }.compactMap { Int($0) }
            years += appleAlbums.compactMap { $0.year }.compactMap { Int($0) }
        case .songs, .artists, .playlists:
            break
        }
        let decades = Set(years.map { $0 / 10 * 10 })
        return decades.sorted(by: >)
    }

    /// Genre options from the Apple albums in the current results.
    private var genreOptions: [String] {
        Array(Set(appleAlbums.compactMap { $0.genre })).sorted()
    }

    private func decadeLabel(_ decade: Int) -> String {
        // Chinese "2020年代", English "2020s".
        if LanguageManager.isCurrentlyEnglish() {
            return "\(decade)s"
        }
        return "\(decade)年代"
    }

    private func clearFilters() {
        decadeFilter = nil
        genreFilter = nil
        languageFilter = nil
    }

    // MARK: Body

    var body: some View {
        List {
            // Yingxia `MusicView` (`MusicView.swift:68,71`): the kind
            // chips and the filters only show once something is
            // searched; with an empty field the page shows the
            // recent searches instead.
            if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                kindChipsSection
                filterSection
            }

            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !viewModel.recentSearches.queries.isEmpty {
                Section {
                    // Yingxia `RecentSearches` (`GlassKit.swift:1196`):
                    // a "Recent Searches" title row with a Clear
                    // button above the chips.
                    HStack(alignment: .firstTextBaseline) {
                        Text(L.string("search.recentTitle"))
                            .font(.headline)
                        Spacer()
                        Button(L.string("home.clear")) {
                            viewModel.recentSearches.clear()
                        }
                        .buttonStyle(.plain)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    }
                    // (1.0.47) 0 vertical insets, 16 horizontal, so
                    // the title and the chips below it line up with
                    // the 16-inset result rows.
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    ScrollStrip {
                        GlassGroup(spacing: 8) {
                            HStack(spacing: 8) {
                                ForEach(viewModel.recentSearches.queries.prefix(8), id: \.self) { recent in
                                    Button {
                                        query = recent
                                        submitSearch()
                                    } label: {
                                        Text(recent)
                                    }
                                    .buttonStyle(GlassChipStyle(selected: false))
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .padding(.bottom, 8)
                    // (1.0.40) Rows sit on the theme canvas: the
                    // background/separator modifiers live ON each
                    // row, never on the Section or the List — the
                    // 1.0.39 round put them on the Section and CI
                    // plugin-ios rejected them (Build #255).
                    // Yingxia's search page has no white boxes —
                    // it is a ScrollView + LazyVStack on the canvas
                    // (`MusicView`, MusicView.swift:50), rows with
                    // no separators.
                    // (1.0.47) 0 vertical insets, 16 horizontal, as
                    // the title row above it.
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }

            if hasSearched, !failures.isEmpty {
                Section {
                    ForEach(failures, id: \.self) { platform in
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

            // Yingxia `content` (`MusicView.swift:228`): the spinner
            // only while busy with nothing found yet — a bare
            // ProgressView, full width, 80pt of vertical room.
            if isSearching, results.isEmpty, collections.isEmpty, artists.isEmpty, appleSongs.isEmpty, appleAlbums.isEmpty {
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
                    // Yingxia `content` (`MusicView.swift:241`):
                    // `EmptyResults` with the decrease symbol, a
                    // Reset Filters action. (The filters message has
                    // no string key yet — see the handoff.)
                    Section {
                        emptyState(symbol: "line.3.horizontal.decrease",
                                   title: L.string("search.noFilteredResults"), message: nil,
                                   actionTitle: L.string("search.filter.clearAll"),
                                   actionSymbol: "arrow.counterclockwise",
                                   actionPerform: { clearFilters() })
                    }
                } else if results.isEmpty, collections.isEmpty, artists.isEmpty, appleSongs.isEmpty, appleAlbums.isEmpty {
                    if !failures.isEmpty {
                        // Every platform failed: a failure state
                        // with a retry, not an empty state
                        // (Yingxia `ErrorState`, `MusicView.swift:232`).
                        Section {
                            emptyState(symbol: "exclamationmark.triangle.fill",
                                       title: L.string("search.failed"), message: nil,
                                       problem: true,
                                       actionTitle: L.string("search.retry"),
                                       actionSymbol: "arrow.clockwise",
                                       actionPerform: { Task { await runSearch() } })
                        }
                    } else {
                        // Yingxia `content` (`MusicView.swift:247`):
                        // `EmptyResults` with the music-note symbol.
                        Section {
                            emptyState(symbol: "music.note",
                                       title: L.string("search.noSongs"),
                                       message: L.string("search.noSongsHint"))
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
        // (`MusicLayout.rowSpacing`, `MusicView.swift:387`): the
        // List default put ~37pt between the chips/filter rows and
        // the first result row. With the 2pt section spacing and
        // the first row's 1pt top inset, the gap above the first
        // result row is 2 + 1 + 6 = 9pt (Yingxia: 2 + 6 = 8pt).
        .listSectionSpacing(2)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ThemeBackdrop(settings: viewModel.settingsStore.settings) }
        .navigationTitle(L.string("search.title"))
        .navigationBarTitleDisplayMode(.inline)
        .modifier(PushedSearchField(query: $query, prompt: L.string("search.prompt")))
        .onSubmit(of: .search) {
            submitSearch()
        }
        .onChange(of: query) { newValue in
            debounceTask?.cancel()
            saveMessageKey = nil
            let text = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                results = []
                collections = []
                artists = []
                appleSongs = []
                appleAlbums = []
                failures = []
                hasSearched = false
                isSearching = false
                return
            }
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
        }
        .task {
            // Opened from the home search box with a query: run it.
            if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !hasSearched {
                await runSearch()
            }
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
                            .buttonStyle(GlassChipStyle(selected: selectedKind == kind))
                        }
                    }
                }
                // Yingxia `kinds` (`MusicView.swift:211-217`): the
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

    /// Platform chips (which catalogs to ask) + the filter menus
    /// the current kind can use. Yingxia's facets
    /// (`MusicSearchFilter.swift:33-39`): playlists have none,
    /// albums only the year; songs and artists have all three.
    /// Our data narrows that further — a menu appears only when
    /// it changes what this kind shows: albums carry a year (and
    /// Apple albums a genre), songs and albums carry text the
    /// language filter can read, but the artists list is never
    /// filtered and playlists carry no year. There is no section
    /// header: Yingxia's filters row has none.
    private var filterSection: some View {
        Section {
            ScrollStrip {
                GlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach([MusicPlatform.qq, .netease, .kuwo, .migu], id: \.self) { platform in
                            Button {
                                if selectedPlatforms.contains(platform) {
                                    selectedPlatforms.remove(platform)
                                } else {
                                    selectedPlatforms.insert(platform)
                                }
                                Task { await runSearch() }
                            } label: {
                                Text(L.platformName(platform))
                            }
                            .buttonStyle(GlassChipStyle(selected: selectedPlatforms.contains(platform)))
                        }
                    }
                }
            }
            // (1.0.47) 0 vertical insets, 16 horizontal: the chips
            // row carries no bottom padding of its own, so the
            // section gap below it is the 2pt section spacing
            // alone, as in Yingxia's LazyVStack.
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            if selectedKind == .albums || selectedKind == .songs {
                HStack(spacing: 8) {
                    if selectedKind == .albums, !decadeOptions.isEmpty {
                        Menu {
                            filterCheckedItem(L.string("search.filter.any"), on: decadeFilter == nil) {
                                decadeFilter = nil
                            }
                            ForEach(decadeOptions, id: \.self) { decade in
                                filterCheckedItem(decadeLabel(decade), on: decadeFilter == decade) {
                                    decadeFilter = decade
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
                    if selectedKind == .albums, !genreOptions.isEmpty {
                        Menu {
                            filterCheckedItem(L.string("search.filter.any"), on: genreFilter == nil) {
                                genreFilter = nil
                            }
                            ForEach(genreOptions, id: \.self) { genre in
                                filterCheckedItem(genre, on: genreFilter == genre) {
                                    genreFilter = genre
                                }
                            }
                        } label: {
                            filterMenuLabel(
                                title: L.string("search.filter.genre"),
                                selected: genreFilter
                            )
                        }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    }
                    if selectedKind == .songs || selectedKind == .albums {
                        Menu {
                            filterCheckedItem(L.string("search.filter.any"), on: languageFilter == nil) {
                                languageFilter = nil
                            }
                            ForEach(SearchLanguage.allCases, id: \.self) { language in
                                filterCheckedItem(language.title(), on: languageFilter == language) {
                                    languageFilter = language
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
                // (1.0.47) 0 vertical insets, 16 horizontal, as the
                // platform-chips row above it.
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
    }

    /// A filter menu item with Yingxia's checkmark on the chosen
    /// value (`MusicView.swift:327-330` `checked()`).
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
                HStack {
                    TextField(L.string("search.playlistTitle"), text: $playlistTitle)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button(L.string("search.savePlaylist")) {
                        Task { await saveResults() }
                    }
                    .disabled(playlistTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                // (1.0.47) 0 vertical insets, 16 horizontal, so the
                // save row lines up with the 16-inset track rows
                // below it.
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                if let saveMessageKey {
                    Text(L.string(saveMessageKey))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            Section {
                ForEach(Array(filteredTracks.enumerated()), id: \.element.id) { index, track in
                    MusicTrackRow(track: track, viewModel: viewModel)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            playResults(from: index)
                        }
                        .contextMenu {
                            searchTrackMenu(track, index: index)
                        }
                }
                // (1.0.47) Yingxia's row rhythm
                // (`MusicView.swift:387,521`): 2pt between rows, 6pt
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

    @ViewBuilder
    private var artistsSection: some View {
        if !artists.isEmpty {
            Section {
                ForEach(Array(artists.enumerated()), id: \.element.id) { _, artist in
                    NavigationLink {
                        MusicArtistView(name: artist.name, artist: artist, viewModel: viewModel)
                    } label: {
                        artistRow(artist)
                    }
                }
                // (1.0.47) Same 1pt/16pt row insets as the song
                // rows: 6pt of row padding above and below, 2pt
                // between rows (6 + 1 + 1 + 6 = 14pt cover to
                // cover, Yingxia `MusicView.swift:387,521`).
                .listRowInsets(EdgeInsets(top: 1, leading: 16, bottom: 1, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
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
                // (`MusicView.swift:387,801-830`).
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
                // (`MusicView.swift:387,801-830`).
                .listRowInsets(EdgeInsets(top: 1, leading: 16, bottom: 1, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
    }

    /// The search row's long-press menu, in Yingxia's order
    /// (`MusicView.swift:522-544`): Like, Play Next, Add to Up
    /// Next, Add to Playlist, View Artist, View Album, Play MV,
    /// then Download after a divider. Icons are Yingxia's:
    /// artist "music.mic", album "square.stack", MV
    /// "music.note.tv" (`MusicVideoViews.swift:70`).
    @ViewBuilder
    private func searchTrackMenu(_ track: PlaylistTrack, index: Int) -> some View {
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
            playMusicVideo(for: track, at: index)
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
    private func playMusicVideo(for track: PlaylistTrack, at index: Int) {
        if viewModel.player.currentTrack?.videoId == track.videoId {
            viewModel.player.openMusicVideo()
            return
        }
        playResults(from: index)
        Task {
            try? await Task.sleep(for: .milliseconds(800))
            if viewModel.player.currentTrack?.videoId == track.videoId {
                viewModel.player.openMusicVideo()
            }
        }
    }

    // MARK: Search

    /// Submit (return key / search button): record the recent
    /// search, run it, then auto-play a strong direct hit — the
    /// first result whose title + artist match the query. A weak
    /// match never auto-plays.
    private func submitSearch() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        debounceTask?.cancel()
        viewModel.recentSearches.add(text)
        Task {
            await runSearch()
            if let first = filteredTracks.first, isStrongDirectHit(first, query: text) {
                playResults(from: 0)
            }
        }
    }

    /// Strong direct hit: the normalized query is the title, the
    /// title + artist (either order), or holds both the title and
    /// the artist. Title-only is NOT enough (that is what
    /// `MusicMatching.isDirectHit` checks, and it auto-plays too
    /// eagerly for a bare song name).
    private func isStrongDirectHit(_ track: PlaylistTrack, query: String) -> Bool {
        let wanted = MusicMatching.normalize(query)
        guard !wanted.isEmpty else { return false }
        let title = MusicMatching.normalize(track.title)
        guard !title.isEmpty else { return false }
        if title == wanted { return true }
        let artist = MusicMatching.normalize(track.artist ?? "")
        guard !artist.isEmpty else { return false }
        if wanted == title + artist || wanted == artist + title { return true }
        return wanted.contains(title) && wanted.contains(artist)
    }

    /// One catalog's song search, deep when asked (Yingxia
    /// `searchesDeep`, `MusicSearchModel.swift:135-141`): page 1,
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
        if playlistTitle.isEmpty { playlistTitle = text }
        defer { isSearching = false }
        // Songs: the selected catalogs in parallel, plus the
        // enabled extensions (Phase 4). The merge order is fixed
        // (QQ, NetEase, Migu, Kuwo — Yingxia's order) rather than
        // task-completion order, so a result keeps its place
        // between searches; `merge(query:)` ranks exact matches
        // first (see MusicMatching). When a filter is active,
        // search deep (Yingxia `searchesDeep`,
        // `MusicSearchModel.swift:135-141`): songs fetch a second
        // page per catalog, because the filter throws most of
        // page 1 away. `merge` dedups across the two pages.
        let extCatalogs = viewModel.extSources.catalogs()
        let deep = hasActiveFilters
        let perPlatform = await withTaskGroup(of: (MusicPlatform, [PlaylistTrack]?).self) { group in
            if selectedPlatforms.contains(.qq) {
                group.addTask { (.qq, try? await Self.searchDeep(QQMusicCatalog(), text, deep: deep)) }
            }
            if selectedPlatforms.contains(.netease) {
                group.addTask { (.netease, try? await Self.searchDeep(NeteaseMusicCatalog(), text, deep: deep)) }
            }
            if selectedPlatforms.contains(.migu) {
                group.addTask { (.migu, try? await Self.searchDeep(MiguMusicCatalog(), text, deep: deep)) }
            }
            if selectedPlatforms.contains(.kuwo) {
                group.addTask { (.kuwo, try? await Self.searchDeep(KuwoMusicCatalog(), text, deep: deep)) }
            }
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
            guard selectedPlatforms.contains(platform) else { continue }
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
        // Collections (albums + playlists, QQ + NetEase), artists
        // (NetEase + Apple Music) and Apple metadata (songs +
        // albums) run in parallel with the songs above and land
        // in their own sections. Each is best-effort: a failure
        // leaves its section empty, never blocks the songs.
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
        async let neteaseArtists = {
            // Artists are always deep in Yingxia
            // (`MusicSearchModel.swift:135-141`): two pages per
            // catalog, merged and deduped by name below.
            let first = (try? await NeteaseMusicCatalog().searchArtists(text, page: 1)) ?? []
            let second = (try? await NeteaseMusicCatalog().searchArtists(text, page: 2)) ?? []
            return first + second
        }()
        let apple = AppleMusicCatalog()
        async let appleSongs = (try? await apple.searchSongs(text)) ?? []
        async let appleAlbums = (try? await apple.searchAlbums(text)) ?? []
        async let appleArtists = (try? await apple.searchArtists(text)) ?? []
        let ranked = MusicCollections.rank(
            (await albumLists).flatMap { $0 } + (await playlistLists).flatMap { $0 }, query: text)
        collections = Array(ranked.prefix(10))
        // Artists: NetEase first (photo, counts), then Apple;
        // the same name from both shows once.
        var seenNames: Set<String> = []
        // `await` cannot sit after `+`, so await each async-let
        // binding into its own value first.
        let neteaseList = await neteaseArtists
        let appleList = await appleArtists
        artists = Array((neteaseList + appleList).filter { artist in
            seenNames.insert(SourcedSearch.normalize(artist.name)).inserted
        }.prefix(10))
        self.appleSongs = Array((await appleSongs).prefix(10))
        self.appleAlbums = Array((await appleAlbums).prefix(10))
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

    // MARK: Play / save

    /// Play the (filtered) results as an ephemeral playlist (never
    /// saved): the player owns the queue, the shelf is untouched.
    private func playResults(from index: Int) {
        guard !filteredTracks.isEmpty else { return }
        let playlist = SavedPlaylist(
            playlistId: "search-\(UUID().uuidString)",
            title: query.trimmingCharacters(in: .whitespacesAndNewlines),
            sourceInput: "",
            isComplete: true,
            tracks: filteredTracks,
            source: filteredTracks.first?.source
        )
        viewModel.player.play(playlist: playlist, at: index)
    }

    private func saveResults() async {
        let title = playlistTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        if await viewModel.saveSourcedPlaylist(title: title, tracks: filteredTracks) {
            saveMessageKey = "search.saved"
        } else {
            saveMessageKey = "search.saveFailed"
        }
    }

    // MARK: Rows

    /// Yingxia `MusicCollectionRow` (`MusicView.swift:674`): HStack
    /// gap 14, 48pt art, VStack spacing 3, title `.headline`,
    /// subtitle `.subheadline` secondary (subtitle · N songs ·
    /// year · platform, `MusicCollectionView.details`,
    /// `MusicView.swift:863`), chevron `.subheadline` semibold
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

    /// Yingxia `MusicCollectionView.details` (`MusicView.swift:863`):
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

    /// Yingxia `MusicCollectionRow`'s menu (`MusicView.swift:696`):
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

    private func artistRow(_ artist: MusicArtist) -> some View {
        HStack(spacing: 12) {
            if let cover = artist.artworkURL {
                AsyncImage(url: cover) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.secondary.opacity(0.2)
                }
                .frame(width: 48, height: 48)
                .clipShape(Circle())
            } else {
                Image(systemName: "person.circle.fill")
                    .font(.system(size: 48))
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(artist.name)
                    .font(.subheadline)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if let albums = artist.albumCount {
                        Text(String(format: L.string("artist.albumsCount"), albums))
                    }
                    if let songs = artist.songCount {
                        Text(String(format: L.string("artist.songsCount"), songs))
                    }
                    if artist.platform == nil {
                        Text(L.string("search.appleMusic"))
                            .font(.caption2)
                            .fontWeight(.semibold)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.15))
                            .clipShape(Capsule())
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        }
        // (1.0.47) 6pt above and below, like every other result
        // row on this page (`collectionRow`, Yingxia
        // `MusicCollectionRow`, `MusicView.swift:801-830`): this
        // row had no vertical padding, so artist rows stacked
        // 2pt apart. Yingxia has no artist-results row in search
        // — kind `.artists` shows tracks (`MusicView.swift:301`)
        // — so the 6pt follows this page's own collection rows.
        .padding(.vertical, 6)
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
        // `MusicCollectionRow`, `MusicView.swift:801-830`): this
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
    /// `MusicTrackRow.showsFavoriteMark`, `MusicView.swift:476`).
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

    /// Yingxia `MusicTrackRow` (`MusicView.swift:473`): the subtitle is artist + album joined with " · "
    /// on unnumbered rows, artist only on numbered rows (the album is the number's column). A blank
    /// artist and no album read as no subtitle instead of an empty line. (1.0.40: the old comment
    /// claimed Yingxia never shows the album — the source says the opposite.)
    private var subtitleText: String? {
        let parts = [track.displayArtist, index == nil ? track.album : nil]
            .compactMap { $0 }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " · ")
    }

    /// Version pills, shown in Chinese like Yingxia's
    /// ("现场" / "混音") instead of the matcher's raw English
    /// words ("live" / "remix"). Chinese tags pass through.
    private var versionTags: [String] {
        // Yingxia `MusicTrackRow` (`MusicView.swift:507`): every
        // tag, sorted — no cap.
        Array(MusicVersionTag.tags(in: track.title).sorted()).map { Self.displayVersionTag($0) }
    }

    private static func displayVersionTag(_ tag: String) -> String {
        switch tag {
        case "live", "live版": return "现场"
        case "remix": return "混音"
        case "dj": return "DJ"
        case "instrumental": return "伴奏"
        case "acoustic": return "原声"
        case "cover": return "翻唱"
        case "unplugged": return "不插电"
        case "remaster", "remastered": return "重制"
        case "demo": return "小样"
        case "ktv": return "KTV"
        default: return tag
        }
    }

    /// Yingxia `MusicTrackRow` (`MusicView.swift:473`): HStack gap 14, 48pt art (or a number
    /// `.subheadline` monospacedDigit secondary in an art×0.6 column), VStack spacing 3, title
    /// `.headline` (theme accent when current), subtitle `.subheadline` secondary, tags as `Pill`s
    /// after the spacer, activity mark 24×24, heart.fill `DownloadState.size` semibold rose when
    /// liked (13pt on iOS: `DownloadMetrics.thumb` is 46, so `size` is 13 —
    /// `DownloadsView.swift:1473,539`), duration `.subheadline` monospaced with a hidden "00:00"
    /// for a steady column, row `.padding(.vertical, 6)` (10 when numbered). (1.0.43: the heart was
    /// 24pt, the tags were capped at two, and the liked page's heart sat inside the row instead of
    /// beside it. The download-state slot has no port: this plugin's store holds finished files only,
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
            if showsFavoriteMark, viewModel.isLikedSync(track: track) {
                Image(systemName: "heart.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(red: 0.95, green: 0.38, blue: 0.42))
                    .accessibilityHidden(true)
            }
            if let duration = track.durationSeconds {
                ZStack(alignment: .trailing) {
                    Text("00:00").hidden()
                    Text(formatTrackDuration(duration))
                }
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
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

// MARK: - Pushed search field (Yingxia #2443)

/// The pushed search page's field, after Yingxia's `musicLikedSearch` (`MusicView.swift:1114`, #2443):
/// on iOS 26+ a pinned Liquid Glass field under the navigation bar instead of a second `.searchable`
/// drawer — pushing from the home's `.searchable` drawer (`AlohaHomeView`, `placement:
/// .navigationBarDrawer(displayMode: .always)`) to this page's own `.searchable` drawer made UIKit hide
/// both bars' Liquid Glass capsules until the navigation transition finished. Below iOS 26 the system
/// drawer stays: the bug is iOS 26+ Liquid Glass only.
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
/// `MusicLikedSearchBar` (`MusicView.swift:1126`) verbatim in structure, with the page's prompt.
/// Used by the pushed search page and by the liked-songs page (Yingxia's `musicLikedSearch`,
/// `MusicView.swift:1114`). Submit still reaches the page's `.onSubmit(of: .search)`; the field
/// itself only drops focus, as Yingxia's does.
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
        // Yingxia `MusicLikedSearchBar` (`MusicView.swift:1126`):
        // 16pt horizontal is `Layout.gutter` on iOS
        // (`GlassKit.swift:627`), and the bar caps at
        // `Layout.maxWidth` (1240, `GlassKit.swift:661`).
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .frame(maxWidth: 1240)
        .frame(maxWidth: .infinity)
    }
}
