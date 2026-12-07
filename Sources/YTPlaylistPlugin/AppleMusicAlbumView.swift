import SwiftUI

// MARK: - Apple Music album page (metadata only)
//
// The tracks of one Apple Music album, from the iTunes Lookup API.
// Metadata only: the rows show title, track number and duration,
// but there is no play action — Apple Music audio needs MusicKit,
// which this plugin does not have (see AppleMusicCatalog). The
// note under the header says so, so a tap that does nothing is
// never a surprise. A song's album opens here from the search
// page's Apple Music section.

struct AppleMusicAlbumView: View {
    let metadata: AppleMusicMetadata
    @ObservedObject var viewModel: YTPlaylistViewModel
    @State private var tracks: [AppleMusicMetadata] = []
    @State private var isLoading = false
    @State private var loadFailed = false

    var body: some View {
        List {
            Section {
                HStack(alignment: .top, spacing: 16) {
                    if let cover = metadata.artworkURL {
                        AsyncImage(url: cover) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Color.secondary.opacity(0.2)
                        }
                        .frame(width: 120, height: 120)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    } else {
                        Image(systemName: "opticaldisc")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                            .frame(width: 120, height: 120)
                            .background(Color.secondary.opacity(0.2))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(metadata.title)
                            .font(.title3.weight(.semibold))
                            .lineLimit(3)
                        if let artist = metadata.artist {
                            Button {
                                viewModel.artistDestination = artist
                            } label: {
                                Text(artist)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            .buttonStyle(.plain)
                        }
                        HStack(spacing: 6) {
                            if let year = metadata.year {
                                Text(year)
                            }
                            if let genre = metadata.genre {
                                Text(genre)
                            }
                            if let count = metadata.trackCount {
                                Text(String(format: L.string("home.tracksCount"), count))
                            }
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        Text(L.string("apple.metadataOnlyNote"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            if isLoading, tracks.isEmpty {
                Section {
                    ProgressView(L.string("collection.loading"))
                }
            } else if loadFailed, tracks.isEmpty {
                Section {
                    Label(L.string("collection.loadFailed"), systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else if !tracks.isEmpty {
                Section {
                    ForEach(tracks) { track in
                        HStack(spacing: 12) {
                            if let number = track.trackNumber {
                                Text("\(number)")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 28, alignment: .trailing)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title)
                                    .font(.subheadline)
                                    .lineLimit(2)
                                if let artist = track.artist {
                                    Text(artist)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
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
                } header: {
                    Text(String(format: L.string("tracklist.header"), tracks.count))
                }
            }
        }
        .navigationTitle(metadata.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await loadTracks()
        }
    }

    private func loadTracks() async {
        guard let collectionID = metadata.collectionID else { return }
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            tracks = try await AppleMusicCatalog().albumTracks(collectionID: collectionID)
            loadFailed = false
        } catch {
            loadFailed = true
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
