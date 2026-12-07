import SwiftUI

// MARK: - Music search (QQ + NetEase catalogs, channels for playback)
//
// Searches the QQ and NetEase catalogs in parallel (Yingxia's
// MusicSearchModel, adapted: one combined list, platform badges,
// per-platform failure rows) and plays a result through the
// channel chain — the same `playCurrent` branch as a saved sourced
// playlist. Results can also be saved as a playlist into the
// 收藏歌单 shelf, where they behave like any other saved list
// (except they never auto-sync: there is no upstream list to
// re-fetch).
//
// QQ search answers code 2001 to anonymous callers from datacenter
// IPs; on a phone (residential IP) it answers normally. A failure
// is shown as a per-platform row, not a blocking error, so the
// other platform's results still play.

struct MusicSearchView: View {
    @ObservedObject var viewModel: YTPlaylistViewModel
    @State private var query = ""
    @State private var results: [PlaylistTrack] = []
    @State private var failures: [MusicPlatform] = []
    @State private var isSearching = false
    @State private var hasSearched = false
    @State private var debounceTask: Task<Void, Never>?
    @State private var playlistTitle = ""
    @State private var saveMessageKey: String?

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
                    .onChange(of: query) { _, newValue in
                        debounceTask?.cancel()
                        saveMessageKey = nil
                        let text = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty else {
                            results = []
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
                    }
                } header: {
                    Text(String(format: L.string("search.resultsHeader"), results.count))
                }
            } else if hasSearched, !isSearching {
                Section {
                    Text(L.string("search.noResults"))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(L.string("search.title"))
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: Search

    private func runSearch() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        isSearching = true
        hasSearched = true
        if playlistTitle.isEmpty { playlistTitle = text }
        defer { isSearching = false }
        let qq = QQMusicCatalog()
        let netease = NeteaseMusicCatalog()
        let perPlatform = await withTaskGroup(of: (MusicPlatform, [PlaylistTrack]?).self) { group in
            group.addTask { (.qq, try? await qq.search(text, page: 1)) }
            group.addTask { (.netease, try? await netease.search(text, page: 1)) }
            var collected: [(MusicPlatform, [PlaylistTrack]?)] = []
            for await item in group { collected.append(item) }
            return collected
        }
        var mergedLists: [[PlaylistTrack]] = []
        var failed: [MusicPlatform] = []
        for (platform, tracks) in perPlatform {
            if let tracks {
                mergedLists.append(tracks)
            } else {
                failed.append(platform)
            }
        }
        results = SourcedSearch.merge(mergedLists)
        failures = failed
    }

    // MARK: Play / save

    /// Play the results as an ephemeral playlist (never saved):
    /// the player owns the queue, the shelf is untouched.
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
