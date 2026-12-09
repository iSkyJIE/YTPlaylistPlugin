import SwiftUI

// MARK: - Apple Music album page (metadata only, 1.0.9 spec §5)
//
// The tracks of one Apple Music album, from the iTunes Lookup API.
// Header: 150pt cover, purple "Album" kind word, title
// .title2.bold (at most 2 lines), a details line (artist · year ·
// genre · track count), and the metadata-only note. Metadata only:
// the rows show title, track number and duration, but there is no
// play action — Apple Music audio needs MusicKit, which this
// plugin does not have (see AppleMusicCatalog). The note under the
// header says so, so a tap that does nothing is never a surprise.
// A song's album opens here from the search page's Apple Music
// section.

struct AppleMusicAlbumView: View {
    let metadata: AppleMusicMetadata
    @ObservedObject var viewModel: AlohaViewModel
    @State private var tracks: [AppleMusicMetadata] = []
    @State private var isLoading = false
    @State private var loadFailed = false

    /// The details line: artist · year · genre · track count.
    private var detailsText: String {
        var parts: [String] = []
        if let artist = metadata.artist, !artist.isEmpty {
            parts.append(artist)
        }
        if let year = metadata.year {
            parts.append(year)
        }
        if let genre = metadata.genre {
            parts.append(genre)
        }
        if let count = metadata.trackCount {
            parts.append(String(format: L.string("home.tracksCount"), count))
        }
        return parts.joined(separator: " · ")
    }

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
                        .frame(width: 150, height: 150)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    } else {
                        Image(systemName: "opticaldisc")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                            .frame(width: 150, height: 150)
                            .background(Color.secondary.opacity(0.2))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        // Yingxia collection header: the kind caption
                        // takes the theme accent (`Brand.accent`).
                        Text(L.string("collection.album"))
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(viewModel.settingsStore.settings.themeAccent)
                        Text(metadata.title)
                            .font(.title2.bold())
                            .lineLimit(2)
                        if let artist = metadata.artist, !artist.isEmpty {
                            Button {
                                viewModel.artistDestination = artist
                            } label: {
                                Text(detailsText)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text(detailsText)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Text(L.string("apple.metadataOnlyNote"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
                .listRowSeparator(.hidden)
            }
            // (1.0.39) Rows sit on the theme canvas: each
            // Section clears its rows and hides their
            // separators. Yingxia's album page is its
            // collection page, a ScrollView + LazyVStack on the
            // canvas (`MusicCollectionView`,
            // MusicView.swift:854), rows with no separators.
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            if isLoading, tracks.isEmpty {
                Section {
                    ProgressView(L.string("collection.loading"))
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else if loadFailed, tracks.isEmpty {
                Section {
                    Label(L.string("collection.loadFailed"), systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else if !tracks.isEmpty {
                Section {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { _, track in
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
                                    .lineLimit(1)
                                if let artist = track.displayArtist {
                                    Text(artist)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            if let duration = track.durationSeconds {
                                Text(formatTrackDuration(duration))
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text(String(format: L.string("tracklist.header"), tracks.count))
                }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
        // Same no-card treatment as the collection page
        // (1.0.12): Yingxia's album page lays its header and
        // tracks straight on the page background.
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        // The theme canvas (1.0.35, Yingxia `screenBackdrop`).
        // The frame is Yingxia's `screenBackdrop` itself, which
        // sizes the canvas to the whole page (1.0.37). (1.0.39)
        // The 1.0.37 round put `.listRowBackground(Color.clear)`
        // on the List itself; that never reaches the rows — the
        // modifier belongs on the row, here each Section — so on
        // device the header and the tracks still rendered as
        // white boxes with hairline separators (Jack 2026-12-08
        // 15:39 HST).
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ThemeBackdrop(settings: viewModel.settingsStore.settings) }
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
}
