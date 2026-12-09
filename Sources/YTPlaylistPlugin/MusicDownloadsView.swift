import SwiftUI
import UIKit

// MARK: - Downloads (1.0.9)
//
// The downloaded tracks, from the downloads store (model layer).
// Header (Yingxia `MusicDownloadsView.header`,
// MusicDownloadsView.swift:134-160): a counts line ("%lld songs
// · size", `.subheadline` monospacedDigit secondary). Yingxia's
// header also carries Play / Shuffle / Delete Cached Items, which
// are not here: the player has no local-file queue —
// `playCurrent` resolves every queue track through the network —
// so Play would stream the songs instead of playing the saved
// files, and Delete All needs strings this file may not add (see
// the handoff). Each row is Yingxia's `MusicTrackRow`
// (`MusicView.swift:473`): 48pt placeholder art, title, artist,
// activity mark, liked heart, duration; export lives in the row's
// menu, with Like and View Artist ahead of it, as in Yingxia's
// row menu. Swipe to delete. Tapping a row plays the local file
// through `player.playLocalFile` — the whole list as a queue has
// no port, for the same no-local-queue reason as the missing Play
// button.

struct MusicDownloadsView: View {
    @ObservedObject var downloadsStore: DownloadsStore
    /// Held for the local-play handoff: once the player adds
    /// `playLocalFile(url:track:)`, the row tap plays through it
    /// instead of exporting. Not used yet — see the file header.
    let player: PlayerViewModel
    /// For the theme accent and the per-row liked check (1.0.40).
    @ObservedObject var viewModel: AlohaViewModel
    /// The prepared export copy the share sheet reads (Yingxia
    /// `CachedExportPresenter`, `DownloadsView.swift:27-52`); the
    /// sheet presents off this, never off the cache file itself.
    @State private var preparedExport: PreparedExport?
    /// While the copy is being prepared, Yingxia shows its
    /// "Preparing to export…" card (`DownloadsView.swift:61`).
    @State private var isPreparingExport = false
    /// Prepare failed — Yingxia reports it on `store.error`
    /// (`DownloadsView.swift:69`) instead of opening a blank sheet.
    @State private var showExportFailed = false

    init(downloadsStore: DownloadsStore, player: PlayerViewModel, viewModel: AlohaViewModel) {
        self.downloadsStore = downloadsStore
        self.player = player
        self.viewModel = viewModel
    }

    /// The counts line (Yingxia `MusicDownloadsView.header`,
    /// `MusicDownloadsView.swift:139-141`): "%lld songs · size".
    /// Same formatter as the home downloads row.
    private var downloadsSubtitle: String {
        var parts = [String(format: L.string("home.tracksCount"), downloadsStore.tracks.count)]
        let totalSize = downloadsStore.tracks.reduce(Int64(0)) { $0 + $1.size }
        if totalSize > 0 { parts.append(Self.sizeFormatter.string(fromByteCount: totalSize)) }
        return parts.joined(separator: " · ")
    }

    private static let sizeFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    var body: some View {
        List {
            Section {
                Text(downloadsSubtitle)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 20)
                    // (1.0.47) The header row's own insets are 0
                    // vertical (they must not add to the 20) and 16
                    // horizontal, so it lines up with the 16-inset
                    // track rows below it.
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            if downloadsStore.tracks.isEmpty {
                Section {
                    // Yingxia's empty state
                    // (`MusicDownloadsView.swift:56-58`): an
                    // `EmptyResults` — the `arrow.down.circle`
                    // symbol, "No Cached Songs", and the message
                    // line — on the theme canvas.
                    emptyState(symbol: "arrow.down.circle", title: L.string("downloads.empty"),
                               message: L.string("downloads.emptyMessage"), settings: player.themeSettings)
                }
            } else {
                Section {
                    ForEach(downloadsStore.tracks) { track in
                        // Yingxia `MusicTrackRow` (`MusicView.swift:473`): HStack gap 14, 48pt art, VStack
                        // spacing 3, title `.headline` (theme accent when current), subtitle `.subheadline`
                        // secondary, activity mark, heart when liked, duration `.subheadline` monospaced
                        // with a hidden "00:00", row `.padding(.vertical, 6)`; export lives in the row's
                        // menu, as in Yingxia. (1.0.75: the art is the saved cover and the subtitle is
                        // artist · album, per Yingxia — the 1.0.40 note that "the downloaded file has no
                        // album" is gone with the model gap.)
                        let playlistTrack = PlaylistTrack(videoId: track.id, title: track.title, artist: track.artist, durationSeconds: track.duration, coverURLString: track.coverURLString, album: track.album)
                        let isCurrent = player.currentTrack?.videoId == track.id
                        HStack(spacing: 14) {
                            // Yingxia `MusicTrackRow`
                            // (`App/MusicView.swift:491`):
                            // `MusicArtwork(url: track.artwork,
                            // size: MusicLayout.art)` — 48pt
                            // (`MusicView.swift:344-345`), symbol
                            // "music.note" when there is no cover
                            // (`App/MusicMiniPlayer.swift:8`). The
                            // AsyncImage + placeholder shape is the
                            // one the favorites rows already use.
                            if let cover = track.coverURL {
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
                                    .foregroundStyle(isCurrent ? player.themeAccent : .primary)
                                    .lineLimit(1)
                                Text(downloadSubtitle(for: track))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            if isCurrent {
                                Group {
                                    if player.isResolving {
                                        ProgressView()
                                    } else if player.isPlaying {
                                        Image(systemName: "waveform")
                                            .foregroundStyle(player.themeAccent)
                                    } else {
                                        Image(systemName: "speaker.wave.2.fill")
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(width: 24, height: 24)
                            }
                            if viewModel.isLikedSync(track: playlistTrack) {
                                Image(systemName: "heart.fill")
                                    // (1.0.47) Yingxia's row heart is
                                    // 17pt on iOS (`MusicRowHeart`,
                                    // `MusicView.swift:650-652`) — this
                                    // row drew it at 24pt, visibly
                                    // bigger than every other song row.
                                    .font(.system(size: 17, weight: .medium))
                                    // Yingxia `Brand.rose` (App/GlassKit.swift:613), fixed across themes.
                                    .foregroundStyle(Color(red: 0.95, green: 0.38, blue: 0.42))
                                    .accessibilityHidden(true)
                            }
                            if let duration = track.duration {
                                ZStack(alignment: .trailing) {
                                    Text("00:00").hidden()
                                    Text(formatTrackDuration(duration))
                                }
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            play(track)
                        }
                        .contextMenu {
                            // Yingxia `MusicTrackRow`'s menu
                            // (`MusicView.swift:526-545`): Favorite
                            // first, then Go to Artist, then
                            // Export. (Play Next / Add to Up Next
                            // are not here: the player has no
                            // local-file queue, so queueing a
                            // downloaded track would stream it
                            // instead of playing the saved file.)
                            Button {
                                Task { await viewModel.toggleLike(track: playlistTrack) }
                            } label: {
                                Label(
                                    L.string(viewModel.isLikedSync(track: playlistTrack) ? "favorites.unlike" : "favorites.like"),
                                    systemImage: viewModel.isLikedSync(track: playlistTrack) ? "heart.slash" : "heart")
                            }
                            if let artist = track.displayArtist {
                                Button {
                                    viewModel.artistDestination = artist
                                } label: {
                                    Label(L.string("artist.viewArtist"), systemImage: "person")
                                }
                            }
                            Button {
                                share(track)
                            } label: {
                                Label(L.string("downloads.export"), systemImage: "square.and.arrow.up")
                            }
                        }
                    }
                    .onDelete { offsets in
                        let doomed = offsets.map { downloadsStore.tracks[$0] }
                        for track in doomed {
                            try? downloadsStore.delete(track)
                        }
                        downloadsStore.refresh()
                    }
                    // (1.0.40) Rows sit on the theme canvas: the
                    // background/separator modifiers live ON the
                    // ForEach, never on the Section or the List —
                    // the 1.0.39 round put them on the Section
                    // and CI plugin-ios rejected them (Build
                    // #255). Yingxia's downloads page is a
                    // ScrollView + LazyVStack on the canvas
                    // (`MusicDownloadsView`,
                    // MusicDownloadsView.swift:20 `.screenBackdrop()`,
                    // list at :54), rows with no separators.
                    // (1.0.47) Yingxia's row rhythm
                    // (`MusicView.swift:387,521`): 2pt between rows,
                    // 6pt above and below an unnumbered row, so
                    // cover to cover is 6 + 2 + 6 = 14pt. A List
                    // stacks its rows at 0, so each row takes 1pt
                    // of inset top and bottom (6 + 1 + 1 + 6 = 14pt).
                    // Leading/trailing 16 is `Layout.gutter`.
                    .listRowInsets(EdgeInsets(top: 1, leading: 16, bottom: 1, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
        }
        // The theme canvas (1.0.35, Yingxia `screenBackdrop`):
        // a plain List, so its rows stay transparent and the
        // canvas shows — the default grouped List drew opaque
        // section cards over it, and this page showed no theme
        // on device (Jack 2026-12-08 15:17 HST). The frame is
        // Yingxia's `screenBackdrop` itself, which sizes the
        // canvas to the whole page. (1.0.39) The 1.0.37 round
        // put `.listRowBackground(Color.clear)` on the List
        // itself; that never reaches the rows — the modifier
        // belongs on the row — so on device the rows still
        // rendered as a white box with hairline separators
        // (Jack 2026-12-08 15:39 HST). (1.0.40) The 1.0.39 fix
        // put the modifiers on the Section instead; CI
        // plugin-ios rejected that (Build #255), so they now
        // sit on each row / ForEach.
        .listStyle(.plain)
        // (1.0.47) Yingxia's sections sit 2pt apart
        // (`MusicLayout.rowSpacing`, `MusicView.swift:387`).
        // With the header's 20pt bottom padding, the 2pt section
        // spacing and the first row's 1pt top inset, header to
        // first row is 20 + 2 + 1 + 6 = 29pt
        // (Yingxia: 20 + 2 + 6 = 28pt).
        .listSectionSpacing(2)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ThemeBackdrop(settings: player.themeSettings) }
        .navigationTitle(L.string("downloads.title"))
        .navigationBarTitleDisplayMode(.inline)
        // (1.0.54) Yingxia `musicPlayerInset`: this page carries its own strip inset.
        .alohaPlayerInset(player: player, contentGap: 16)
        .task {
            downloadsStore.refresh()
        }
        .sheet(item: $preparedExport) { export in
            ShareSheet(url: export.url)
                // Yingxia `CachedExportPresenter`
                // (`DownloadsView.swift:47-52`): the prepared folder
                // is removed once the sheet has gone, and the
                // prepared value is cleared (`CachedExportActivityView`
                // calls `finished()` on completion) so the next
                // export presents again.
                .onDisappear {
                    export.cleanup()
                    preparedExport = nil
                }
        }
        .alert(L.string("download.exportFailed"), isPresented: $showExportFailed) {
            Button(L.string("home.renameCancel"), role: .cancel) {}
        }
        // Yingxia's "Preparing to export…" card
        // (`DownloadsView.swift:116-128`): a dim over the page with
        // a small material card, spinner + title.
        .overlay {
            if isPreparingExport {
                ZStack {
                    Color.black.opacity(0.18).ignoresSafeArea()
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(L.string("downloads.exportPreparing")).font(.callout)
                    }
                    .padding(.horizontal, 20).padding(.vertical, 14)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .shadow(radius: 12)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// The row subtitle, Yingxia `MusicTrackRow`
    /// (`App/MusicView.swift:497-498`): artist, then album, joined
    /// with " · ", empty parts dropped; the album is left out on a
    /// numbered row — downloads rows are never numbered, so it is
    /// always in. When both are missing, the "unknown artist" copy.
    private func downloadSubtitle(for track: DownloadedTrack) -> String {
        let parts = [track.displayArtist, track.album]
            .compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? L.string("player.unknownArtist") : parts.joined(separator: " · ")
    }

    /// Play a downloaded file through the player (the row tap);
    /// the export button stays on the share action.
    private func play(_ track: DownloadedTrack) {
        let playlistTrack = PlaylistTrack(
            videoId: track.id,
            title: track.title,
            artist: track.artist,
            durationSeconds: track.duration,
            coverURLString: track.coverURLString,
            album: track.album
        )
        player.playLocalFile(url: downloadsStore.fileURL(for: track), track: playlistTrack)
    }

    /// Export a downloaded file (the share button): prepare a copy
    /// under the song's name first, then open the share sheet on
    /// the copy — Yingxia `CachedExportPresenter`
    /// (`DownloadsView.swift:27-71`) + `exportAction`
    /// (`MusicDownloadsView.swift:166-178`). The old code handed
    /// the cache file itself to the sheet, and every cached file
    /// was `<id>.tmp`, so the sheet could not tell its type and
    /// opened blank (Jack 2026-12-09 09:32 HST). Only a finished
    /// file exports — this list holds finished files only, and
    /// `prepareExport` throws when the file is gone instead of
    /// opening a sheet on a dead URL; the failure is reported
    /// (Yingxia `store.error`) instead of a silent blank sheet.
    private func share(_ track: DownloadedTrack) {
        guard !isPreparingExport else { return }
        isPreparingExport = true
        Task {
            do {
                let prepared = try downloadsStore.prepareExport(
                    for: track, untitled: L.string("downloads.exportUntitled"))
                isPreparingExport = false
                preparedExport = prepared
            } catch {
                isPreparingExport = false
                showExportFailed = true
            }
        }
    }
}

// MARK: - Share sheet

/// UIActivityViewController over one file URL.
private struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
