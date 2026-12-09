import SwiftUI

// MARK: - Apple Music album page (metadata only, 1.0.9 spec §5)
//
// The tracks of one Apple Music album, from the iTunes Lookup API.
// Header (Yingxia `MusicCollectionView.header`,
// MusicView.swift:868-889): 150pt cover, purple "Album" kind
// word, title .title2.bold (at most 2 lines), a details line
// (.subheadline, at most 3 lines: artist · year · genre · track
// count). Metadata only: the rows show title, track number and
// duration, but there is no play action — Apple Music audio needs
// MusicKit, which this plugin does not have (see
// AppleMusicCatalog). The rows are numbered with the row's
// position, as Yingxia numbers collection tracks
// (`MusicView.swift:893`: `number: index + 1`). A song's album
// opens here from the search page's Apple Music section.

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
                // Yingxia `MusicCollectionView.header`
                // (`MusicView.swift:868-876`): the art row is
                // centered, the art-to-text gap is
                // `MusicLayout.gap * 1.4` (14 * 1.4 = 19.6), the
                // text stack spacing is 8, the details are
                // `.subheadline` with at most 3 lines, and the
                // header carries 24 below it. The cover's corner
                // radius is `MusicArtwork`'s default
                // (`MusicMiniPlayer.swift:36`): max(4, 150 * 0.12)
                // = 18. (No buttons: metadata-only tracks have
                // no play action.)
                HStack(alignment: .center, spacing: 19.6) {
                    if let cover = metadata.artworkURL {
                        AsyncImage(url: cover) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Color.secondary.opacity(0.2)
                        }
                        .frame(width: 150, height: 150)
                        .clipShape(RoundedRectangle(cornerRadius: 18))
                    } else {
                        Image(systemName: "opticaldisc")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                            .frame(width: 150, height: 150)
                            .background(Color.secondary.opacity(0.2))
                            .clipShape(RoundedRectangle(cornerRadius: 18))
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L.string("collection.album"))
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(viewModel.settingsStore.settings.themeAccent)
                        Text(metadata.title)
                            .font(.title2.bold())
                            // (1.0.48) Cap 3, not Yingxia's 2
                            // (`MusicView.swift:1106`): same
                            // narrow-column reason as
                            // `MusicCollectionView` — a long album
                            // title needs the third line to show in
                            // full on the host's ~160-180pt text
                            // column; a title that fits in 2 still
                            // shows 2.
                            .lineLimit(3)
                        if let artist = metadata.artist, !artist.isEmpty {
                            Button {
                                viewModel.artistDestination = artist
                            } label: {
                                Text(detailsText)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    // (1.0.48) Cap 4, not Yingxia's 3
                                    // (`MusicView.swift:1107`), same reason.
                                    .lineLimit(4)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text(detailsText)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(4)
                        }
                    }
                }
                .padding(.bottom, 24)
                // (1.0.47) The header row's own insets are 0
                // vertical (they must not add to the 24) and 16
                // horizontal, so it lines up with the 16-inset
                // track rows below it.
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            // (1.0.40) Rows sit on the theme canvas: the
            // background/separator modifiers live ON each
            // row, never on the Section or the List — the
            // 1.0.39 round put them on the Section and CI
            // plugin-ios rejected them (Build #255). Yingxia's
            // album page is its collection page, a ScrollView
            // + LazyVStack on the canvas (`MusicCollectionView`,
            // MusicView.swift:854), rows with no separators.

            if isLoading, tracks.isEmpty {
                Section {
                    // Yingxia `MusicCollectionView`
                    // (`MusicView.swift:881`): a bare spinner,
                    // full width, 60 above and below — no label.
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 60)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            } else if loadFailed, tracks.isEmpty {
                Section {
                    Label(L.string("collection.loadFailed"), systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    // Yingxia shows an `ErrorState` with retry
                    // (`MusicView.swift:878-884`): a failed load
                    // is retried from here, not by leaving the page.
                    Button(L.string("collection.retry")) {
                        Task { await loadTracks() }
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            } else if !tracks.isEmpty {
                Section {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        // Yingxia `MusicTrackRow` (`MusicView.swift:473`), numbered form: number
                        // `.subheadline` monospacedDigit secondary in an art×0.6 column, title
                        // `.headline`, subtitle `.subheadline` secondary (artist only on numbered rows),
                        // duration `.subheadline` monospaced with a hidden "00:00", row
                        // `.padding(.vertical, 10)`. (Apple metadata tracks carry no audio, so there is
                        // no activity mark or heart here.) The number is always the row's position
                        // (Yingxia `MusicView.swift:893`: `number: index + 1`), never the iTunes track
                        // number — that one repeats across discs.
                        HStack(spacing: 14) {
                            Text("\(index + 1)")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 48 * 0.6, alignment: .trailing)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(track.title)
                                    .font(.headline)
                                    .lineLimit(1)
                                if let artist = track.displayArtist {
                                    Text(artist)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 8)
                            if let duration = track.durationSeconds {
                                ZStack(alignment: .trailing) {
                                    Text("00:00").hidden()
                                    Text(formatTrackDuration(duration))
                                }
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 10)
                    }
                    // (1.0.47) Yingxia's numbered-row rhythm
                    // (`MusicView.swift:387,521`): 2pt between rows,
                    // 10pt above and below, so number to number is
                    // 10 + 2 + 10 = 22pt. A List stacks its rows at
                    // 0, so each row takes 1pt of inset top and
                    // bottom (10 + 1 + 1 + 10 = 22pt).
                    // Leading/trailing 16 is `Layout.gutter`.
                    .listRowInsets(EdgeInsets(top: 1, leading: 16, bottom: 1, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
        }
        // Same no-card treatment as the collection page
        // (1.0.12): Yingxia's album page lays its header and
        // tracks straight on the page background.
        .listStyle(.plain)
        // (1.0.47) Yingxia's sections sit 2pt apart
        // (`MusicLayout.rowSpacing`, `MusicView.swift:387`).
        // With the header's 24pt bottom padding, the 2pt section
        // spacing and the first row's 1pt top inset, header to
        // first numbered row is 24 + 2 + 1 + 10 = 37pt
        // (Yingxia: 24 + 2 + 10 = 36pt).
        .listSectionSpacing(2)
        .scrollContentBackground(.hidden)
        // The theme canvas (1.0.35, Yingxia `screenBackdrop`).
        // The frame is Yingxia's `screenBackdrop` itself, which
        // sizes the canvas to the whole page (1.0.37). (1.0.39)
        // The 1.0.37 round put `.listRowBackground(Color.clear)`
        // on the List itself; that never reaches the rows — the
        // modifier belongs on the row — so on device the header
        // and the tracks still rendered as white boxes with
        // hairline separators (Jack 2026-12-08 15:39 HST).
        // (1.0.40) The 1.0.39 fix put the modifiers on the
        // Section instead; CI plugin-ios rejected that (Build
        // #255), so they now sit on each row / ForEach.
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
