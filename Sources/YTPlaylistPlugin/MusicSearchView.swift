import SwiftUI

// MARK: - Music search (QQ / NetEase / Kuwo / Migu catalogs, channels for playback)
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
// QQ search answers code 2001 to anonymous callers from datacenter
// IPs; on a phone (residential IP) it answers normally. A failure
// is shown as a per-platform row, not a blocking error, so the
// other platforms' results still play.

struct MusicSearchView: View {
    @ObservedObject var viewModel: YTPlaylistViewModel
    @State private var query = ""
    @State private var results: [PlaylistTrack] = []
    @State private var collections: [MusicCollection] = []
    @State private var artists: [MusicArtist] = []
    @State private var appleSongs: [AppleMusicMetadata] = []
    @State private var appleAlbums: [AppleMusicMetadata] = []
    @State private var failures: [MusicPlatform] = []
    /// Search filters (Phase 4): which catalogs to ask, which
    /// version of a song to keep. All four catalogs on by
    /// default; the quality segment below binds the same setting
    /// the settings page edits (it applies at play time).
    @State private var selectedPlatforms: Set<MusicPlatform> = [.qq, .netease, .kuwo, .migu]
    @State private var versionFilter: SearchVersionFilter = .all
    @State private var isSearching = false
    @State private var hasSearched = false
    @State private var debounceTask: Task<Void, Never>?
    @State private var playlistTitle = ""
    @State private var saveMessageKey: String?
    /// An Apple album pushed from an Apple song row (the song's
    /// own album, synthesized from its collection ID).
    @State private var appleAlbumDestination: AppleMusicMetadata?

    var body: some View {
        List {
            Section {
                TextField(L.string("search.placeholder"), text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit {
                        debounceTask?.cancel()
                        Task { await runSearch() }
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
                if isSearching {
                    ProgressView(L.string("search.searching"))
                }
            }

            Section {
                ScrollView(.horizontal, showsIndicators: false) {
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
                                    .font(.subheadline)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(selectedPlatforms.contains(platform) ? Color.accentColor : Color.secondary.opacity(0.15))
                                    .foregroundStyle(selectedPlatforms.contains(platform) ? .white : .primary)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Picker(L.string("search.filter.version"), selection: $versionFilter) {
                    ForEach(SearchVersionFilter.allCases, id: \.self) { filter in
                        Text(versionLabel(filter)).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: versionFilter) { _ in
                    Task { await runSearch() }
                }
                Picker(L.string("settings.audioQuality"), selection: Binding(
                    get: { viewModel.settingsStore.settings.audioQuality },
                    set: { viewModel.settingsStore.settings.audioQuality = $0 }
                )) {
                    ForEach(AudioQualityPreference.allCases, id: \.self) { quality in
                        Text(audioQualityLabel(quality)).tag(quality)
                    }
                }
                .pickerStyle(.segmented)
            } header: {
                Text(L.string("search.filter.title"))
            }

            if hasSearched, !failures.isEmpty {
                Section {
                    ForEach(failures, id: \.self) { platform in
                        Label(
                            String(format: L.string("search.platformFailed"), L.platformName(platform)),
                            systemImage: "exclamationmark.triangle"
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                }
            }

            if !results.isEmpty {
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
                    if let saveMessageKey {
                        Text(L.string(saveMessageKey))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    ForEach(Array(results.enumerated()), id: \.element.id) { index, track in
                        searchRow(track)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                playResults(from: index)
                            }
                            .contextMenu {
                                Button {
                                    Task { await viewModel.toggleLike(track: track) }
                                } label: {
                                    Label(
                                        L.string(viewModel.isLikedSync(track: track) ? "favorites.unlike" : "favorites.like"),
                                        systemImage: viewModel.isLikedSync(track: track) ? "heart.slash" : "heart")
                                }
                                if let artist = track.artist, !artist.isEmpty {
                                    Button {
                                        viewModel.artistDestination = artist
                                    } label: {
                                        Label(L.string("artist.viewArtist"), systemImage: "person")
                                    }
                                }
                                if MusicAlbumLookup.canLook(track) {
                                    Button {
                                        Task { await viewModel.openAlbum(for: track) }
                                    } label: {
                                        Label(L.string("collection.viewAlbum"), systemImage: "opticaldisc")
                                    }
                                }
                            }
                    }
                } header: {
                    Text(String(format: L.string("search.resultsHeader"), results.count))
                }
            }

            if !collections.isEmpty {
                Section {
                    ForEach(collections) { collection in
                        NavigationLink {
                            MusicCollectionView(collection: collection, viewModel: viewModel)
                        } label: {
                            collectionRow(collection)
                        }
                    }
                } header: {
                    Text(L.string("search.collectionsHeader"))
                }
            }

            if !artists.isEmpty {
                Section {
                    ForEach(artists) { artist in
                        NavigationLink {
                            MusicArtistView(name: artist.name, artist: artist, viewModel: viewModel)
                        } label: {
                            artistRow(artist)
                        }
                    }
                } header: {
                    Text(L.string("search.artistsHeader"))
                }
            }

            if !appleSongs.isEmpty || !appleAlbums.isEmpty {
                Section {
                    ForEach(appleSongs) { song in
                        Button {
                            openAppleAlbum(for: song)
                        } label: {
                            appleRow(song)
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach(appleAlbums) { album in
                        NavigationLink {
                            AppleMusicAlbumView(metadata: album, viewModel: viewModel)
                        } label: {
                            appleRow(album)
                        }
                    }
                } header: {
                    Text(L.string("search.appleHeader"))
                } footer: {
                    Text(L.string("apple.metadataOnlyNote"))
                }
            }

            if results.isEmpty, collections.isEmpty, artists.isEmpty, appleSongs.isEmpty, appleAlbums.isEmpty,
               hasSearched, !isSearching {
                Section {
                    Text(L.string("search.noResults"))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(L.string("search.title"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: Binding(
            get: { appleAlbumDestination != nil },
            set: { if !$0 { appleAlbumDestination = nil } }
        )) {
            if let album = appleAlbumDestination {
                AppleMusicAlbumView(metadata: album, viewModel: viewModel)
            }
        }
    }

    // MARK: Search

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
        // first (see MusicMatching). The version filter applies
        // after the merge, so a filtered-out version never hides
        // the same recording in another version.
        let extCatalogs = viewModel.extSources.catalogs()
        let perPlatform = await withTaskGroup(of: (MusicPlatform, [PlaylistTrack]?).self) { group in
            if selectedPlatforms.contains(.qq) {
                group.addTask { (.qq, try? await QQMusicCatalog().search(text, page: 1)) }
            }
            if selectedPlatforms.contains(.netease) {
                group.addTask { (.netease, try? await NeteaseMusicCatalog().search(text, page: 1)) }
            }
            if selectedPlatforms.contains(.migu) {
                group.addTask { (.migu, try? await MiguMusicCatalog().search(text, page: 1)) }
            }
            if selectedPlatforms.contains(.kuwo) {
                group.addTask { (.kuwo, try? await KuwoMusicCatalog().search(text, page: 1)) }
            }
            for catalog in extCatalogs {
                group.addTask { (.ext, try? await catalog.search(text, page: 1)) }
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
        let extResults = perPlatform.filter { $0.0 == .ext }.compactMap { $0.1 }
        if !extResults.isEmpty {
            mergedLists.append(contentsOf: extResults)
        } else if !extCatalogs.isEmpty, perPlatform.contains(where: { $0.0 == .ext && $0.1 == nil }) {
            failed.append(.ext)
        }
        let merged = SourcedSearch.merge(mergedLists, query: text)
        results = merged.filter { versionFilter.matches($0) }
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
        async let neteaseArtists = (try? await NeteaseMusicCatalog().searchArtists(text, page: 1)) ?? []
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

    /// Play the results as an ephemeral playlist (never saved):
    /// the player owns the queue, the shelf is untouched.
    /// Picker labels, as literal keys so `check-project.py`
    /// can verify every one is defined in both languages.
    private func versionLabel(_ filter: SearchVersionFilter) -> String {
        switch filter {
        case .all: return L.string("search.filter.version.all")
        case .live: return L.string("search.filter.version.live")
        case .remix: return L.string("search.filter.version.remix")
        case .instrumental: return L.string("search.filter.version.instrumental")
        case .cover: return L.string("search.filter.version.cover")
        }
    }

    private func audioQualityLabel(_ quality: AudioQualityPreference) -> String {
        switch quality {
        case .auto: return L.string("settings.audioQuality.auto")
        case .high: return L.string("settings.audioQuality.high")
        case .standard: return L.string("settings.audioQuality.standard")
        }
    }

    private func playResults(from index: Int) {
        guard !results.isEmpty else { return }
        let playlist = SavedPlaylist(
            playlistId: "search-\(UUID().uuidString)",
            title: query.trimmingCharacters(in: .whitespacesAndNewlines),
            sourceInput: "",
            isComplete: true,
            tracks: results,
            source: results.first?.source
        )
        viewModel.player.play(playlist: playlist, at: index)
    }

    private func saveResults() async {
        let title = playlistTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        if await viewModel.saveSourcedPlaylist(title: title, tracks: results) {
            saveMessageKey = "search.saved"
        } else {
            saveMessageKey = "search.saveFailed"
        }
    }

    // MARK: Rows

    private func collectionRow(_ collection: MusicCollection) -> some View {
        HStack(spacing: 12) {
            if let cover = collection.artworkURL {
                AsyncImage(url: cover) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.secondary.opacity(0.2)
                }
                .frame(width: 56, height: 42)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                Image(systemName: collection.kind == .album ? "opticaldisc" : "music.note.list")
                    .frame(width: 56, height: 42)
                    .background(Color.secondary.opacity(0.2))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(collection.title)
                    .font(.subheadline)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    if let subtitle = collection.subtitle {
                        Text(subtitle)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text(L.string(collection.kind == .album ? "collection.album" : "collection.playlist"))
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.15))
                        .clipShape(Capsule())
                }
            }
            Spacer()
            if let count = collection.trackCount {
                Text(String(format: L.string("home.tracksCount"), count))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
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
                .frame(width: 56, height: 42)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                Image(systemName: metadata.kind == .album ? "opticaldisc" : "music.note")
                    .frame(width: 56, height: 42)
                    .background(Color.secondary.opacity(0.2))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(metadata.title)
                    .font(.subheadline)
                    .lineLimit(2)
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
                Text(formatDuration(duration))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func searchRow(_ track: PlaylistTrack) -> some View {
        HStack(spacing: 12) {
            if let cover = track.coverURL {
                AsyncImage(url: cover) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.secondary.opacity(0.2)
                }
                .frame(width: 56, height: 42)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                Image(systemName: "music.note")
                    .frame(width: 56, height: 42)
                    .background(Color.secondary.opacity(0.2))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.subheadline)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    if let artist = track.artist {
                        Text(artist)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let source = track.source,
                       let platform = MusicPlatform(rawValue: source.rawValue) {
                        Text(L.platformName(platform))
                            .font(.caption2)
                            .fontWeight(.semibold)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.15))
                            .clipShape(Capsule())
                    }
                }
            }
            Spacer()
            if let duration = track.durationSeconds {
                Text(formatDuration(duration))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}

// MARK: - Search version filter (Phase 4)

/// Which version of a song to keep in search results. Tags come
/// from MusicMatching (lowercase, normalized): "live" covers the
/// live family (live / 现场 / 演唱会), "remix" the remix family,
/// "instrumental" the instrumental family (incl. 伴奏), "cover"
/// the cover family (incl. 翻唱).
private enum SearchVersionFilter: String, CaseIterable {
    case all, live, remix, instrumental, cover

    func matches(_ track: PlaylistTrack) -> Bool {
        switch self {
        case .all: return true
        case .live:
            let tags = MusicVersionTag.tags(in: track.title)
            return tags.contains("live") || tags.contains("现场") || tags.contains("演唱会") || tags.contains("live版")
        case .remix:
            let tags = MusicVersionTag.tags(in: track.title)
            return tags.contains("remix") || tags.contains("dj")
        case .instrumental:
            let tags = MusicVersionTag.tags(in: track.title)
            return tags.contains("instrumental") || tags.contains("伴奏") || tags.contains("伴奏版") || tags.contains("纯音乐")
        case .cover:
            let tags = MusicVersionTag.tags(in: track.title)
            return tags.contains("cover") || tags.contains("翻唱")
        }
    }
}
