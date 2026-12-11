import SwiftUI
import UniformTypeIdentifiers

// MARK: - Choose Lyrics (1.0.102, Yingxia `MusicLyricsPicker`,
// `App/MusicLyricsPicker.swift:8-200`, adapted)
//
// Per-song alternatives: platform lyrics, a manually searched
// TTML entry, or a local file. The pick is kept for this song
// (Yingxia `MusicLyricsChoice`); Automatic goes back to the
// lyrics found by themselves. Adaptations: Yingxia's TTML search
// goes through `MusicTTMLSearchService`; Aloha's goes through
// the existing `TTMLLyricsSource.searchResults` (same
// `/search` endpoint, same item shape). Yingxia's import parses
// on a detached task and stores via `MusicImportedLyricsStore`;
// Aloha's parses with the same acceptance gate
// (`TTMLLyricsSource.lyricsFromTTML`) and stores via
// `LyricsImportedStore`. The editor stays in the More menu
// (Aloha's own hand-edit feature — Yingxia has no hand-edit
// editor, so the menu keeps both entries; see
// `NowPlayingMoreMenu`).

/// Per-song lyric alternatives for the track playing (Yingxia
/// `MusicLyricsPicker`, `App/MusicLyricsPicker.swift:8-200`).
struct LyricsPickerView: View {
    private enum Source: Hashable { case platforms, ttml }

    @ObservedObject var store: LyricsStore
    let track: PlaylistTrack
    /// The theme's accent for the picked row's checkmark
    /// (1.0.125: no system accent, Classic included).
    let accent: Color
    @Environment(\.dismiss) private var dismiss
    @State private var source = Source.platforms
    @State private var query = ""
    @State private var ttmlQuery = ""
    @State private var results: [MusicLyricsCandidate] = []
    @State private var ttmlResults: [MusicTTMLSearchResult] = []
    @State private var searching = false
    @State private var searched = false
    @State private var searchFailed = false
    @State private var searchRun = 0
    @State private var selectionRun = 0
    @State private var searchTask: Task<Void, Never>?
    @State private var selectionTask: Task<Void, Never>?
    @State private var initialized = false
    @State private var loading: String?
    @State private var failed: String?
    @State private var importing = false
    @State private var choosingFile = false
    @State private var importSongKey: String?
    @State private var importFailed = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        cancelRequests()
                        Task { await store.useFoundLyrics(for: track) }
                        dismiss()
                    } label: {
                        row(title: L.string("lyrics.script.automatic"), detail: L.string("lyrics.choose.automaticDetail"), trailing: nil,
                            checked: store.pickedCandidate == nil && !store.hasImportedLyrics)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("music.lyricsPicker.automatic")
                    Button {
                        importSongKey = LyricsMirrorStore.trackKey(track)
                        choosingFile = true
                        importing = true
                    } label: {
                        row(title: L.string("lyrics.choose.importTTML"),
                            detail: (store.hasImportedLyrics ? store.lyrics?.sourceLabel : nil) ?? L.string("lyrics.choose.importDetail"),
                            trailing: nil, checked: store.hasImportedLyrics, entryID: "import")
                    }
                    .buttonStyle(.plain)
                    .disabled(loading != nil)
                    .accessibilityIdentifier("music.lyricsPicker.import")
                }
                Section {
                    if searching {
                        ProgressView(L.string("lyrics.loadingShort"))
                            .accessibilityIdentifier("music.lyricsPicker.searching")
                    } else if searchFailed {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L.string("lyrics.choose.searchFailed")).font(.headline)
                            Text(L.string("lyrics.choose.searchFailedNote")).foregroundStyle(.secondary)
                            Button(L.string("collection.retry")) { search() }
                                .accessibilityIdentifier("music.lyricsPicker.retry")
                        }
                        .padding(.vertical, 4)
                    } else if searched, results.isEmpty, ttmlResults.isEmpty {
                        Text(L.string("lyrics.choose.noResults")).foregroundStyle(.secondary)
                            .accessibilityIdentifier("music.lyricsPicker.empty")
                    } else if source == .ttml, !searched {
                        Text(L.string("lyrics.choose.ttmlIdle")).foregroundStyle(.secondary)
                            .accessibilityIdentifier("music.lyricsPicker.idle")
                    }
                    if source == .platforms {
                        ForEach(results) { candidate in
                            Button { pick(candidate) } label: {
                                row(title: candidate.title, detail: detail(candidate), trailing: candidate,
                                    checked: store.pickedCandidate?.id == candidate.id, entryID: candidate.id)
                            }
                            .buttonStyle(.plain)
                            .disabled(loading != nil)
                            .accessibilityIdentifier("music.lyricsPicker.platform." + candidate.id)
                        }
                    } else {
                        ForEach(ttmlResults) { candidate in
                            Button { pickTTML(candidate) } label: {
                                row(title: candidate.title,
                                    detail: (candidate.artists + [candidate.album].compactMap { $0 }).filter { !$0.isEmpty }.joined(separator: " · "),
                                    trailing: nil, checked: false, entryID: "ttml:" + candidate.id, sourceName: candidate.sourceName)
                            }
                            .buttonStyle(.plain)
                            .disabled(loading != nil)
                            .accessibilityIdentifier("music.lyricsPicker.ttml." + candidate.id)
                        }
                    }
                } header: {
                    Text(source == .ttml ? "AMLL TTML DB" : L.string("lyrics.choose.platforms"))
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        if source == .ttml {
                            Text(L.string("lyrics.choose.ttmlNote"))
                        }
                        Text(L.string("lyrics.choose.pickNote"))
                    }
                }
            }
            // Keep text editing out of the native List row's button event handling.
            .safeAreaInset(edge: .top, spacing: 0) { searchControls }
            .navigationTitle(L.string("lyrics.choose.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L.string("settings.done")) { dismiss() }
                }
            }
        }
        .fileImporter(isPresented: $importing,
                      allowedContentTypes: [UTType(filenameExtension: "ttml", conformingTo: .xml) ?? .xml, .xml],
                      allowsMultipleSelection: false,
                      onCompletion: importFile,
                      onCancellation: { choosingFile = false; importSongKey = nil })
        .alert(L.string("lyrics.choose.importFailed"), isPresented: $importFailed) {
            Button(L.string("lyrics.cancel"), role: .cancel) {}
        } message: {
            Text(L.string("lyrics.choose.importFailedNote"))
        }
        .onAppear {
            // Returning from a full-screen document picker must
            // not reset an import already in flight.
            if !initialized { initialized = true; resetForSong() }
        }
        .onChange(of: source) { _, _ in
            cancelRequests()
            if source == .platforms { search() }
        }
        .onDisappear {
            cancelRequests()
            // A document picker may cover the sheet completely on
            // a compact display.
            if !choosingFile { importSongKey = nil }
        }
    }

    private var searchControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(L.string("lyrics.choose.source"), selection: $source) {
                Text(L.string("lyrics.choose.platforms")).tag(Source.platforms)
                    .accessibilityIdentifier("music.lyricsPicker.source.platforms")
                Text(L.string("lyrics.choose.ttml")).tag(Source.ttml)
                    .accessibilityIdentifier("music.lyricsPicker.source.ttml")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("music.lyricsPicker.source")
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(L.string(source == .ttml ? "lyrics.choose.searchHintTTML" : "lyrics.choose.searchHint"), text: queryText)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { search() }
                    .accessibilityIdentifier("music.lyricsPicker.query")
                Button { search() } label: {
                    Text(L.string("lyrics.choose.search")).frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.borderless)
                .disabled(queryText.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || loading != nil)
                .accessibilityIdentifier("music.lyricsPicker.search")
            }
            .frame(minHeight: 44)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.background)
    }

    /// Only user edits invalidate results; changing the initial
    /// query must not cancel its own search.
    private var queryText: Binding<String> {
        Binding {
            source == .ttml ? ttmlQuery : query
        } set: { value in
            if source == .ttml { ttmlQuery = value } else { query = value }
            cancelRequests()
        }
    }

    private func detail(_ candidate: MusicLyricsCandidate) -> String {
        ([candidate.artistLine] + [candidate.album].compactMap { $0 }).filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func row(title: String, detail: String, trailing candidate: MusicLyricsCandidate?, checked: Bool,
                     entryID: String? = nil, sourceName: String? = nil) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(checked ? .semibold : .regular)).lineLimit(1)
                if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
                if let sourceName { Text(sourceName).font(.caption).foregroundStyle(.secondary) }
                if let entryID, failed == entryID {
                    if sourceName != nil {
                        Text(L.string("lyrics.choose.downloadFailed")).font(.footnote).foregroundStyle(.orange)
                            .accessibilityIdentifier("music.lyricsPicker.downloadError")
                        Text(L.string("lyrics.choose.downloadFailedNote")).font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text(L.string("lyrics.choose.noLyrics")).font(.footnote).foregroundStyle(.orange)
                    }
                }
            }
            Spacer(minLength: 8)
            if let candidate {
                VStack(alignment: .trailing, spacing: 2) {
                    if let duration = candidate.duration {
                        Text(Self.time(duration)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    }
                    Text(Self.platformName(candidate.platform)).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            if let entryID, loading == entryID {
                ProgressView().controlSize(.small)
                    .accessibilityIdentifier("music.lyricsPicker.loading")
                    .frame(width: 22)
            } else {
                Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(accent).opacity(checked ? 1 : 0)
                    .frame(width: 22)
            }
        }
        .frame(minHeight: 44)
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(checked ? .isSelected : [])
    }

    private static func time(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded())
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    /// The platform name, through literal keys so
    /// `check-project.py` can verify every one is defined in both
    /// languages (a built key like `"music.platform." + rawValue`
    /// would not be checked).
    private static func platformName(_ platform: MusicPlatform) -> String {
        switch platform {
        case .qq: return L.string("music.platform.qq")
        case .netease: return L.string("music.platform.netease")
        case .kuwo: return L.string("music.platform.kuwo")
        case .migu: return L.string("music.platform.migu")
        case .server: return L.string("music.platform.server")
        case .local: return L.string("music.platform.local")
        case .ext: return L.string("music.platform.ext")
        }
    }

    private func resetForSong() {
        cancelRequests()
        importSongKey = nil
        importing = false
        choosingFile = false
        importFailed = false
        query = MusicLyricsSearch.query(for: track)
        // The official TTML search matches titles, not a combined title-and-artist query.
        ttmlQuery = track.title
        if source == .platforms { search() }
    }

    private func cancelRequests() {
        searchRun += 1
        searchTask?.cancel(); searchTask = nil
        selectionRun += 1
        selectionTask?.cancel(); selectionTask = nil
        searching = false; searched = false; searchFailed = false
        results = []; ttmlResults = []
        loading = nil; failed = nil
    }

    private func searchIsCurrent(_ run: Int, source expected: Source) -> Bool {
        !Task.isCancelled && searchRun == run && source == expected
    }

    private func selectionIsCurrent(_ run: Int) -> Bool {
        !Task.isCancelled && selectionRun == run
    }

    private func search() {
        let text = queryText.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, loading == nil else { return }
        cancelRequests()
        searching = true
        let mine = searchRun, requestedSource = source
        searchTask = Task {
            defer { if mine == searchRun { searching = false; searchTask = nil } }
            do {
                switch requestedSource {
                case .platforms:
                    let found = await MusicLyricsSearch().candidates(text, near: track)
                    guard searchIsCurrent(mine, source: requestedSource) else { return }
                    results = found
                case .ttml:
                    let found = try await TTMLLyricsSource(enabled: true).searchResults(query: text)
                    guard searchIsCurrent(mine, source: requestedSource) else { return }
                    ttmlResults = found
                }
                searched = true; searching = false
            } catch is CancellationError {
                // Cancellation is navigation, not a search error.
            } catch {
                guard searchIsCurrent(mine, source: requestedSource) else { return }
                searchFailed = true
            }
        }
    }

    private func pick(_ candidate: MusicLyricsCandidate) {
        guard source == .platforms, loading == nil else { return }
        selectionRun += 1
        let mine = selectionRun
        loading = candidate.id; failed = nil
        selectionTask = Task {
            defer { if mine == selectionRun { loading = nil; selectionTask = nil } }
            guard selectionIsCurrent(mine) else { return }
            let used = await store.useLyrics(candidate, for: track)
            guard selectionIsCurrent(mine) else { return }
            if used { dismiss() } else { failed = candidate.id }
        }
    }

    private func pickTTML(_ candidate: MusicTTMLSearchResult) {
        guard source == .ttml, loading == nil else { return }
        selectionRun += 1
        let mine = selectionRun, entryID = "ttml:" + candidate.id
        loading = entryID; failed = nil
        selectionTask = Task {
            defer { if mine == selectionRun { loading = nil; selectionTask = nil } }
            guard let lyrics = await TTMLLyricsSource(enabled: true).lyricsForRecord(id: candidate.id) else {
                guard selectionIsCurrent(mine) else { return }
                failed = entryID
                return
            }
            guard selectionIsCurrent(mine) else { return }
            let used = await store.importLyrics(lyrics, name: candidate.sourceName, for: track)
            guard selectionIsCurrent(mine) else { return }
            if used { dismiss() } else { failed = entryID }
        }
    }

    private func importFile(_ result: Result<[URL], Error>) {
        defer { choosingFile = false }
        guard let songKey = importSongKey, songKey == LyricsMirrorStore.trackKey(track) else { return }
        importSongKey = nil
        if case .failure(let error) = result {
            if (error as? CocoaError)?.code != .userCancelled { importFailed = true }
            return
        }
        guard case .success(let urls) = result, let url = urls.first else { return }
        selectionRun += 1
        let mine = selectionRun
        loading = "import"
        selectionTask = Task {
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
                if mine == selectionRun { loading = nil; selectionTask = nil }
            }
            do {
                try Task.checkCancellation()
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let data = try file.read(upToCount: 1_048_577) ?? Data()
                guard data.count <= 1_048_576, let text = String(data: data, encoding: .utf8),
                      let lyrics = TTMLLyricsSource.lyricsFromTTML(text) else {
                    importFailed = true
                    return
                }
                guard selectionIsCurrent(mine) else { return }
                let used = await store.importLyrics(lyrics, name: url.lastPathComponent, for: track)
                guard selectionIsCurrent(mine) else { return }
                if used { dismiss() } else { importFailed = true }
            } catch is CancellationError {
            } catch {
                guard selectionIsCurrent(mine) else { return }
                importFailed = true
            }
        }
    }
}
