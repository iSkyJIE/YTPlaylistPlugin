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
        // (1.0.52) Same List-row defect as `MusicCollectionView`:
        // this page was a List until 1.0.52, and the List row kept
        // the header title and details on one truncated line on
        // device. Yingxia's album page is its collection page, a
        // ScrollView + LazyVStack (`MusicView.swift:1027-1028`),
        // so this page converts to the same container and the caps
        // go back to Yingxia's 2 and 3 (`MusicView.swift:1106-1107`).
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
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
                            // Yingxia's 2 (`MusicView.swift:1106`),
                            // restored in 1.0.52 — see the container
                            // note at the top of `body`.
                            .lineLimit(2)
                        if let artist = metadata.artist, !artist.isEmpty {
                            Button {
                                viewModel.artistDestination = artist
                            } label: {
                                Text(detailsText)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    // Yingxia's 3 (`MusicView.swift:1107`),
                                    // restored in 1.0.52, same reason.
                                    .lineLimit(3)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text(detailsText)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                        }
                    }
                }
                .padding(.bottom, 24)
            // (1.0.52) No List any more: a ScrollView has no
            // separators or row backgrounds to clear, so the
            // `.listRowBackground` / `.listRowSeparator`
            // modifiers are gone with it — and no white boxes,
            // as in Yingxia's ScrollView page
            // (`MusicCollectionView`, MusicView.swift:854).

            if isLoading, tracks.isEmpty {
                // Yingxia `MusicCollectionView`
                // (`MusicView.swift:881`): a bare spinner,
                // full width, 60 above and below — no label.
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 60)
            } else if loadFailed, tracks.isEmpty {
                Label(L.string("collection.loadFailed"), systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                // Yingxia shows an `ErrorState` with retry
                // (`MusicView.swift:878-884`): a failed load
                // is retried from here, not by leaving the page.
                Button(L.string("collection.retry")) {
                    Task { await loadTracks() }
                }
            } else if !tracks.isEmpty {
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
                    // (1.0.52) Yingxia's numbered-row rhythm
                    // (`MusicView.swift:387,521`): 2pt between rows,
                    // 10pt above and below, so number to number is
                    // 10 + 2 + 10 = 22pt — exactly Yingxia's. The
                    // List version faked the 2pt with 1pt of row
                    // inset top and bottom.
            }
        }
        // Yingxia `pageContainer` (`GlassKit.swift:735-740`): 16pt
        // on all sides, content capped at 1240pt wide — same as
        // the liked page since 1.0.47.
        .padding(16)
        .frame(maxWidth: 1240)
        .frame(maxWidth: .infinity)
        }
        // The theme canvas (1.0.35, Yingxia `screenBackdrop`):
        // the ScrollView sits on it directly — no List, so no
        // opaque section cards and no separators to clear.
        // (1.0.52) The `.listStyle` / `.listSectionSpacing` /
        // `.scrollContentBackground` modifiers are gone with the
        // List; the stack's own spacing is the 2pt now.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ThemeBackdrop(settings: viewModel.settingsStore.settings) }
        .navigationTitle(metadata.title)
        .navigationBarTitleDisplayMode(.inline)
        // (1.0.54) Yingxia `musicPlayerInset`: this page carries its own strip inset.
        .alohaPlayerInset(player: viewModel.player)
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
