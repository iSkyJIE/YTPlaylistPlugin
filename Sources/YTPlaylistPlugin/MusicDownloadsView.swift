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
    @State private var shareURL: URL?
    @State private var showShare = false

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
                    // (`MusicDownloadsView.swift:56-58`): the
                    // `arrow.down.circle` symbol, "No Cached
                    // Songs", and a message line. The message has
                    // no string key (this file may not add one),
                    // so the state is the symbol and the existing
                    // title string.
                    Label(L.string("downloads.empty"), systemImage: "arrow.down.circle")
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            } else {
                Section {
                    ForEach(downloadsStore.tracks) { track in
                        // Yingxia `MusicTrackRow` (`MusicView.swift:473`): HStack gap 14, 48pt art, VStack
                        // spacing 3, title `.headline` (theme accent when current), subtitle `.subheadline`
                        // secondary, activity mark, heart when liked, duration `.subheadline` monospaced
                        // with a hidden "00:00", row `.padding(.vertical, 6)`; export lives in the row's
                        // menu, as in Yingxia. (1.0.40: the size · date third line and the visible share
                        // button were invented; the downloaded file has no album, so the subtitle is the
                        // artist alone.)
                        let playlistTrack = PlaylistTrack(videoId: track.id, title: track.title, artist: track.artist, durationSeconds: track.duration)
                        let isCurrent = player.currentTrack?.videoId == track.id
                        HStack(spacing: 14) {
                            Image(systemName: "music.note")
                                .frame(width: 48, height: 48)
                                .background(Color.secondary.opacity(0.2))
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(track.title)
                                    .font(.headline)
                                    .foregroundStyle(isCurrent ? player.themeAccent : .primary)
                                    .lineLimit(1)
                                Text(track.displayArtist ?? L.string("player.unknownArtist"))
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
        // (1.0.53, Task D) The page's bottom margin: Yingxia's
        // pages are ScrollViews with `pageContainer`'s 16pt
        // bottom gutter (`GlassKit.swift:735-740`), and the
        // player strip floats in the safe-area inset below it
        // (`musicPlayerInset`, `MusicPlayerViews.swift:11-36`).
        // This List had no bottom margin — its last row sat flush
        // against the strip / tab bar. `contentMargins` (iOS 17)
        // adds the same 16pt to the scroll content.
        .contentMargins(.bottom, 16)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ThemeBackdrop(settings: player.themeSettings) }
        .navigationTitle(L.string("downloads.title"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            downloadsStore.refresh()
        }
        .sheet(isPresented: $showShare) {
            if let url = shareURL {
                ShareSheet(url: url)
            }
        }
    }

    /// Play a downloaded file through the player (the row tap);
    /// the export button stays on the share action.
    private func play(_ track: DownloadedTrack) {
        let playlistTrack = PlaylistTrack(
            videoId: track.id,
            title: track.title,
            artist: track.artist,
            durationSeconds: track.duration
        )
        player.playLocalFile(url: downloadsStore.fileURL(for: track), track: playlistTrack)
    }

    /// Export a downloaded file (the share button).
    private func share(_ track: DownloadedTrack) {
        shareURL = downloadsStore.fileURL(for: track)
        showShare = true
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
