import SwiftUI
import UIKit

// MARK: - Downloads (1.0.9)
//
// The downloaded tracks, from the downloads store (model layer).
// Header (Yingxia `MusicDownloadsView.header`,
// `App/MusicDownloadsView.swift:133-160`): a counts line ("%lld
// songs · size", `.subheadline` monospacedDigit secondary) with
// Play / Shuffle / Delete Cached Items under it (1.0.77 — the
// player now has a local-file queue: `playCurrent` plays a saved
// song from its file, Yingxia `loadCurrent`,
// `MusicPlaybackSession.swift:784-790`, so Play no longer streams
// the songs). The "Caching" section is here (1.0.76): Yingxia
// `MusicDownloadsView.list` (`MusicDownloadsView.swift:52-96`),
// `MusicPendingActions` (`:343-373`) and `MusicPendingRow`
// (`:377-439`) — one row per song on its way, with progress,
// pause, resume, retry and cancel, two at a time. A finished
// song leaves the queue for the list below. Above the songs,
// the downloaded albums and playlists shelf as 132pt tiles
// (1.0.78): Yingxia `MusicDownloadsView.list`
// (`MusicDownloadsView.swift:82-83`), each tile opening its
// saved songs on their own page
// (`MusicDownloadedCollectionView`, `:182-300`). Each row is Yingxia's
// `MusicTrackRow` (`MusicView.swift:468`): 48pt placeholder art,
// title, artist, activity mark, liked heart, duration; export
// lives in the row's menu, with Like and View Artist ahead of it,
// as in Yingxia's row menu. Swipe to delete. Tapping a row plays
// the whole saved table from that row, through
// `player.playLocalTracks` — the queue, not a single file.

/// Space used by downloads against the rest of the device, as one
/// bar — Yingxia `StorageCard`, on the episode page's
/// `DownloadStorageSection` (`App/DownloadsView.swift:226-239`,
/// 36053c0): the drive icon in `Brand.accent` beside "Storage",
/// "%@ free" on the right, the cache size big and bold with "used
/// by the cache", then — when the device capacity is known — a
/// segmented bar (cache cyan, other, free) with a legend. Not
/// tappable; Yingxia gives it no button and no cleanup entry.
/// Aloha's music page IS the downloads page, so the card sits at
/// the top of this view — Yingxia's own `DownloadsView.content`
/// puts its `DownloadStorageSection` above the queue (`:216`).
/// `DownloadMetrics.thumb` is 46 on iOS
/// (`App/DownloadsView.swift:548`), so the padding is 18 and the
/// bar 10.
private struct StorageCard: View {
    let usage: DownloadStorageUsage
    /// Yingxia `Brand.accent` — the theme accent here.
    let accent: Color
    /// Yingxia `Brand.cyan` — the theme's first decor colour.
    let cyan: Color

    var body: some View {
        let downloads = usage.downloads
        let capacity = usage.capacity ?? 0
        let free = usage.available ?? 0
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "internaldrive.fill").foregroundStyle(accent).accessibilityHidden(true)
                Text(L.string("downloads.storage")).font(.headline)
                Spacer(minLength: 8)
                if usage.available != nil {
                    Text(String(format: L.string("downloads.free"), Self.sizeFormatter.string(fromByteCount: free)))
                        .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(Self.sizeFormatter.string(fromByteCount: downloads))
                    .font(.system(.title, design: .rounded).weight(.bold)).monospacedDigit()
                Text(L.string("downloads.usedByCache")).font(.subheadline).foregroundStyle(.secondary)
            }
            if capacity > 0 {
                GeometryReader { proxy in
                    let width = proxy.size.width
                    let share = { (bytes: Int64) in width * CGFloat(usage.fraction(of: bytes)) }
                    HStack(spacing: 2) {
                        Rectangle().fill(cyan).frame(width: downloads > 0 ? max(4, share(downloads)) : 0)
                        Rectangle().fill(Color.primary.opacity(0.28)).frame(width: share(usage.other))
                        Rectangle().fill(Color.primary.opacity(0.08))
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 10)
                .accessibilityHidden(true)
                HStack(spacing: 18) {
                    legend(cyan, L.string("downloads.offlineCache"), downloads)
                    legend(Color.primary.opacity(0.28), L.string("downloads.other"), usage.other)
                    legend(Color.primary.opacity(0.12), L.string("downloads.freeLabel"), free)
                }
                .font(.caption)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentPanel(cornerRadius: 22)
        .accessibilityElement(children: .combine)
    }

    private func legend(_ color: Color, _ title: String, _ bytes: Int64) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(title).foregroundStyle(.secondary)
            Text(Self.sizeFormatter.string(fromByteCount: bytes)).monospacedDigit()
        }.lineLimit(1)
    }

    private static let sizeFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()
}

struct MusicDownloadsView: View {
    @ObservedObject var downloadsStore: DownloadsStore
    /// The player the rows play through (local queue, theme
    /// accent) and the "Caching" section reads its queue from.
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
    /// Delete All asks first (Yingxia `MusicDownloadsView`,
    /// `App/MusicDownloadsView.swift:30-32`).
    @State private var confirmsDeleteAll = false
    /// The downloaded album/playlist whose songs are open
    /// (1.0.78): a Button + `.navigationDestination`, NOT a
    /// NavigationLink — a List draws its own disclosure chevron
    /// beside every NavigationLink row (the 1.0.47 pattern in
    /// `AlohaHomeView.swift:1784`).
    @State private var selectedDownloadedCollection: DownloadedCollection?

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

    /// The "Caching" title with Pause/Resume All, Retry All and
    /// Cancel All — Yingxia `MusicPendingActions`
    /// (`App/MusicDownloadsView.swift:343-373`): the buttons go
    /// under the title when a phone has no room beside it
    /// (`ViewThatFits`, `MusicDownloadsView.swift:65-75`). The
    /// title is Aloha's own section-title style (`.title2.bold()`,
    /// as the home page's `recentSectionHeader`) — Yingxia's
    /// `SectionHeader` has no separate size to port here.
    private func pendingHeader(queue: DownloadQueue) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 8) {
                Text(L.string("downloads.caching"))
                    .font(.title2.bold())
                Spacer(minLength: 8)
                pendingActions(queue: queue)
            }
            VStack(alignment: .leading, spacing: 10) {
                Text(L.string("downloads.caching"))
                    .font(.title2.bold())
                pendingActions(queue: queue)
            }
        }
        .padding(.bottom, 8)
    }

    /// Pause All (Resume All once paused), Retry All when more
    /// than one song failed, Cancel All — Yingxia
    /// `MusicPendingActions` (`App/MusicDownloadsView.swift:343-373`).
    private func pendingActions(queue: DownloadQueue) -> some View {
        let pending = queue.pending
        let paused = queue.isPaused
        return HStack(spacing: 8) {
            // Failed songs wait for Retry: with only those left
            // there is nothing to pause.
            if pending.contains(where: { $0.status != .failed }) {
                Button {
                    if paused { queue.resumeAll() } else { queue.pauseAll() }
                } label: {
                    Label(L.string(paused ? "downloads.resumeAll" : "downloads.pauseAll"),
                          systemImage: paused ? "play.fill" : "pause.fill")
                }
            }
            // Busy channels fail a run of songs at once; one press
            // tries them all again.
            if pending.filter({ $0.status == .failed }).count > 1 {
                Button { queue.retryFailed() } label: {
                    Label(L.string("downloads.retryAll"), systemImage: "arrow.clockwise")
                }
            }
            Button(role: .destructive) { queue.remove(pending.map(\.id)) } label: {
                Label(L.string("downloads.cancelAll"), systemImage: "xmark")
            }
        }
        .labelStyle(.titleAndIcon)
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .fixedSize()
    }

    /// Downloaded playlists, most recent first — Yingxia
    /// `library.collections.filter { $0.collection.kind == .playlist }`
    /// (`App/MusicDownloadsView.swift:82`).
    private var downloadedPlaylists: [DownloadedCollection] {
        downloadsStore.collections.filter { $0.collection.kind == .playlist }
    }

    /// Downloaded albums, most recent first — Yingxia `:83`.
    private var downloadedAlbums: [DownloadedCollection] {
        downloadsStore.collections.filter { $0.collection.kind == .album }
    }

    /// A row of downloaded albums or playlists — Yingxia `shelf`
    /// (`App/MusicDownloadsView.swift:106-128`, 36053c0): a
    /// section title over a horizontal row of 132pt tiles
    /// (`:105`), 16pt apart, the row reaching the page edge
    /// (`.scrollClipDisabled()`). The title is Aloha's own
    /// `.title2.bold()` (Yingxia's `SectionHeader` has no
    /// separate size to port here — the 1.0.76 note).
    private func shelf(title: String, collections: [DownloadedCollection]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.title2.bold())
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(collections) { entry in
                        Button {
                            selectedDownloadedCollection = entry
                        } label: {
                            MusicDownloadedTile(entry: entry, downloadsStore: downloadsStore)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .scrollClipDisabled()
        }
        .padding(.top, 24)
    }

    var body: some View {
        // (1.0.90) Yingxia's music page is a ScrollView +
        // LazyVStack (`App/MusicDownloadsView.swift:52-54`),
        // not a List: no separators, no swipe-to-delete, rows
        // at `MusicLayout.rowSpacing` (2pt,
        // `MusicView.swift:343`) inside `.pageContainer()`
        // (16pt margins, 1240pt wide,
        // `GlassKit.swift:735-742`) — the same shape the
        // collection page took in 1.0.52.
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                // The storage card (1.0.82) — B5: KEPT, unchanged,
                // by Jack's order (2026-12-10 02:29 HST), even
                // though Yingxia's music page has none (the card
                // lives only on the episode page,
                // `DownloadStorageSection`,
                // `App/DownloadsView.swift:226-239`). Its number
                // is the whole Downloads directory (`.part` files,
                // index JSON, sidecars, Artwork), while the title
                // line below is the completed tracks' size sum.
                if !downloadsStore.tracks.isEmpty || !(player.downloadQueue?.pending.isEmpty ?? true) {
                    StorageCard(usage: downloadsStore.storageUsage, accent: player.themeAccent,
                                cyan: player.themeSettings.themeCyan)
                }
                VStack(alignment: .leading, spacing: 14) {
                    Text(downloadsSubtitle)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                    // Play / Shuffle / Delete Cached Items (1.0.77)
                    // — Yingxia `MusicDownloadsView.header`
                    // (`App/MusicDownloadsView.swift:133-160`):
                    // the counts line, then an HStack(spacing: 10)
                    // of control buttons (`.fixedSize()`). Play is
                    // prominent, tinted with the theme accent, as
                    // on the collection header.
                    HStack(spacing: 10) {
                        Group {
                            Button { playAll() } label: {
                                ControlButtonLabel(title: L.string("collection.play"), systemImage: "play.fill")
                            }
                            .buttonStyle(GlassButtonStyle(prominent: true, tint: player.themeAccent))
                            Button { playShuffled() } label: {
                                ControlButtonLabel(title: L.string("collection.shuffle"), systemImage: "shuffle")
                            }
                            .buttonStyle(GlassButtonStyle())
                        }
                        .disabled(downloadsStore.tracks.isEmpty)
                        // In plain sight rather than in the toolbar:
                        // it also clears songs still on their way
                        // (Yingxia `MusicDownloadsView.swift:153-156`).
                        if !downloadsStore.tracks.isEmpty || !(player.downloadQueue?.pending.isEmpty ?? true) {
                            Button { confirmsDeleteAll = true } label: {
                                Label(L.string("downloads.deleteAll"), systemImage: "trash")
                                    .labelStyle(.iconOnly)
                            }
                            .buttonStyle(GlassButtonStyle())
                            .accessibilityLabel(L.string("downloads.deleteAll"))
                        }
                    }
                    .fixedSize()
                }
                .padding(.bottom, 20)
                // The "Caching" section (1.0.76) — Yingxia
                // `MusicDownloadsView.list`
                // (`App/MusicDownloadsView.swift:52-96`): its own
                // stack above the saved songs, so a finished song
                // moving to the list below leaves this section
                // instead of lingering in it (in one lazy stack
                // its old row stayed on screen). Songs on their
                // way show here with progress, pause, resume,
                // retry and cancel; a failed song stays visible
                // with its reason and a retry — it is not hidden
                // in the Now Playing error bar.
                if let queue = player.downloadQueue, !queue.pending.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        pendingHeader(queue: queue)
                        ForEach(queue.pending) { item in
                            MusicPendingRow(item: item, queue: queue, player: player)
                        }
                    }
                }
                // The downloaded albums and playlists (1.0.78) —
                // Yingxia `MusicDownloadsView.list`
                // (`App/MusicDownloadsView.swift:82-83`): a
                // Playlists shelf and an Albums shelf above the
                // songs, each a 132pt tile row (`:105`, `:106-128`).
                // Each tile opens its saved songs.
                if !downloadsStore.collections.isEmpty {
                    if !downloadedPlaylists.isEmpty {
                        shelf(title: L.string("downloads.playlists"), collections: downloadedPlaylists)
                    }
                    if !downloadedAlbums.isEmpty {
                        shelf(title: L.string("downloads.albums"), collections: downloadedAlbums)
                    }
                }
                // The empty state shows only when there is nothing
                // saved AND nothing on its way — Yingxia's
                // `EmptyResults` guards on the whole library
                // (`MusicDownloadsView.swift:56-58`), pending included.
                if downloadsStore.tracks.isEmpty && (player.downloadQueue?.pending.isEmpty ?? true) {
                    // Yingxia's empty state
                    // (`MusicDownloadsView.swift:56-58`): an
                    // `EmptyResults` — the `arrow.down.circle`
                    // symbol, "No Cached Songs", and the message
                    // line — on the theme canvas. (1.0.90) No
                    // available-space line under it: that line
                    // belongs to the episode page's `EmptyDownloads`
                    // (`App/DownloadsView.swift:627-639`), not here.
                    emptyState(symbol: "arrow.down.circle", title: L.string("downloads.empty"),
                               message: L.string("downloads.emptyMessage"), settings: player.themeSettings)
                } else {
                    // The saved songs are headed "Songs" once
                    // collections exist, "Cached" when songs are
                    // only on their way — Yingxia
                    // `MusicDownloadsView.list`
                    // (`App/MusicDownloadsView.swift:88-90`); no
                    // header when there is neither. (1.0.90) The
                    // guard is `!saved.isEmpty`: with zero saved
                    // songs the title never shows, even when
                    // shelves or pending songs are on the page
                    // (`:84-87`).
                    if !downloadsStore.tracks.isEmpty {
                        Text(L.string(downloadsStore.collections.isEmpty ? "downloads.cached" : "downloads.songs"))
                            .font(.title2.bold())
                            .padding(.top, 24)
                            .padding(.bottom, 8)
                    }
                    ForEach(downloadsStore.tracks) { track in
                        // Yingxia `MusicTrackRow` (`MusicView.swift:468`): HStack gap 14, 48pt art, VStack
                        // spacing 3, title `.headline` (theme accent when current), subtitle `.subheadline`
                        // secondary, version pills after the spacer, activity mark, download-state slot,
                        // heart when liked, duration `.subheadline` monospaced with a hidden "00:00",
                        // row `.padding(.vertical, 6)`; export lives in the row's menu, as in Yingxia.
                        // (1.0.75: the art is the saved cover and the subtitle is artist · album, per
                        // Yingxia — the 1.0.40 note that "the downloaded file has no album" is gone with
                        // the model gap.)
                        let playlistTrack = playlistTrack(for: track)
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
                            // (1.0.81) A cached song's own cover
                            // file first — Yingxia `PosterLoader`
                            // (`App/GlassKit.swift:1471`): saved
                            // songs keep their covers, for
                            // listening with no connection.
                            if let cover = track.coverURL {
                                SavedCoverImage(remote: cover, local: downloadsStore.localArtworkURL(for: track)) { image in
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
                            // Version pills — Yingxia `MusicTrackRow`
                            // (`App/MusicView.swift:500`): every tag,
                            // sorted, after the spacer; the same
                            // labels `MusicTrackRow` draws.
                            ForEach(MusicTrackRow.versionTagLabels(for: track.title), id: \.self) { tag in
                                Text(tag)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .glassSurface(.regular.tint(.secondary.opacity(0.15)), in: Capsule())
                            }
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
                            // The download-state slot — Yingxia
                            // `MusicTrackRow`
                            // (`App/MusicView.swift:503-508`): a
                            // slot `DownloadState.size × 1.2` wide
                            // on every row with a library record.
                            // Every row here is saved, so the slot
                            // is the completed mark: a solid
                            // down-arrow in the theme accent
                            // (`App/DownloadsView.swift:1478-1479`).
                            DownloadState(status: .completed, fraction: 1, accent: player.themeAccent)
                                .frame(width: DownloadState.size * 1.2)
                            if viewModel.isLikedSync(track: playlistTrack) {
                                Image(systemName: "heart.fill")
                                    // Yingxia's row heart is 13pt
                                    // semibold (`MusicTrackRow`,
                                    // `App/MusicView.swift:509-513`;
                                    // `DownloadState.size`, iOS thumb
                                    // 46 → 13,
                                    // `App/DownloadsView.swift:1473,548`).
                                    .font(.system(size: 13, weight: .semibold))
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
                            // (`App/MusicView.swift:527-545`): Favorite
                            // first, then Go to Artist, then a
                            // Divider and the download item, then
                            // Export. (Play Next / Add to Up Next
                            // are not ported yet.)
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
                            Divider()
                            MusicDownloadMenuItems {
                                removeDownload(track)
                            }
                            Button {
                                share(track)
                            } label: {
                                Label(L.string("downloads.export"), systemImage: "square.and.arrow.up")
                            }
                        }
                    }
                }
            }
            // Yingxia `pageContainer` (`GlassKit.swift:735-742`):
            // 16pt on all sides, content capped at 1240pt wide.
            .padding(16)
            .frame(maxWidth: 1240)
            .frame(maxWidth: .infinity)
        }
        // The theme canvas (1.0.35, Yingxia `screenBackdrop`):
        // the canvas shows through the ScrollView — the old List
        // drew opaque section cards over it, and this page showed
        // no theme on device (Jack 2026-12-08 15:17 HST). The
        // frame is Yingxia's `screenBackdrop` itself, which sizes
        // the canvas to the whole page.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ThemeBackdrop(settings: player.themeSettings) }
        .navigationTitle(L.string("downloads.title"))
        .navigationBarTitleDisplayMode(.inline)
        // A downloaded album/playlist opens its saved songs
        // (1.0.78) — Yingxia `MusicDownloadedTile`'s `RouteLink`
        // (`App/MusicDownloadsView.swift:303-341`): a Button +
        // `.navigationDestination`, NOT a NavigationLink (the
        // 1.0.47 pattern — a List draws its own disclosure
        // chevron beside every NavigationLink row).
        .navigationDestination(isPresented: Binding(
            get: { selectedDownloadedCollection != nil },
            set: { if !$0 { selectedDownloadedCollection = nil } }
        )) {
            if let entry = selectedDownloadedCollection {
                MusicDownloadedCollectionView(id: entry.id, downloadsStore: downloadsStore, player: player, viewModel: viewModel)
            }
        }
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
        // Delete All asks first — Yingxia `MusicDownloadsView`
        // (`App/MusicDownloadsView.swift:30-32`): "Delete all cached
        // songs?" with a destructive "Delete Cached Items".
        .confirmationDialog(L.string("downloads.deleteAllConfirm"), isPresented: $confirmsDeleteAll, titleVisibility: .visible) {
            Button(L.string("downloads.deleteAll"), role: .destructive) { deleteAll() }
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

    /// The saved table as play tracks, in the store's order — the
    /// queue the row tap and the header Play / Shuffle share
    /// (Yingxia `MusicDownloadsView.list`,
    /// `App/MusicDownloadsView.swift:88-91`: `tracks` in order,
    /// `start: index`).
    private var cachedTracks: [PlaylistTrack] {
        downloadsStore.tracks.map { playlistTrack(for: $0) }
    }

    /// One saved song as a play track (1.0.75: cover + album ride
    /// along so the mini bar / Now Playing get the cover).
    private func playlistTrack(for track: DownloadedTrack) -> PlaylistTrack {
        PlaylistTrack(videoId: track.id, title: track.title, artist: track.artist, durationSeconds: track.duration, coverURLString: track.coverURLString, album: track.album)
    }

    /// Play the whole cached table from the top — Yingxia header
    /// (`App/MusicDownloadsView.swift:142-144`).
    private func playAll() {
        player.playLocalTracks(cachedTracks, at: 0)
    }

    /// Shuffle the whole cached table — Yingxia header
    /// (`App/MusicDownloadsView.swift:146-148`).
    private func playShuffled() {
        player.playLocalTracksShuffled(cachedTracks)
    }

    /// Delete every cached song, saved or still on its way —
    /// Yingxia (`App/MusicDownloadsView.swift:30-32`):
    /// `library.remove(library.items.map(\.id))`. The queue's
    /// `remove` cancels the transfer of a song still on its way
    /// (1.0.76), as Yingxia's `remove` stops it
    /// (`MusicDownloads.swift:130-134`).
    private func deleteAll() {
        for track in downloadsStore.tracks {
            try? downloadsStore.delete(track)
        }
        if let queue = player.downloadQueue {
            queue.remove(queue.pending.map(\.id))
        }
        downloadsStore.refresh()
    }

    /// Play the downloaded table from the tapped row — Yingxia
    /// `MusicDownloadsView.list`
    /// (`App/MusicDownloadsView.swift:88-91`):
    /// `store.music.play(MusicQueue(tracks: tracks, start: index,
    /// source: Self.title))`. Each song plays from its file
    /// (`playCurrent`'s local branch); a file that went missing
    /// since the list was read falls back to the network, as
    /// Yingxia's `forgetMissing` describes
    /// (`MusicDownloads.swift:157-162`).
    private func play(_ track: DownloadedTrack) {
        let tracks = cachedTracks
        guard let index = tracks.firstIndex(where: { $0.videoId == track.id }) else { return }
        player.playLocalTracks(tracks, at: index)
    }

    /// Remove one saved song from the cache — Yingxia
    /// `MusicDownloadLibrary.remove(_:)`
    /// (`Sources/TVCore/MusicDownloads.swift:129-148`): stop its
    /// transfer first, then delete the file; the collections
    /// that kept it drop it, and a cover no saved song shows
    /// anymore goes too. The same path the row menu and the
    /// collection page's row menu take (`DownloadsStore.delete`,
    /// plus the queue stop that `removeCollection` already does).
    private func removeDownload(_ track: DownloadedTrack) {
        player.downloadQueue?.remove([track.id])
        try? downloadsStore.delete(track)
    }

    /// Export a downloaded file (the share button): prepare a copy
    /// under the song's name first, then open the share sheet on
    /// the copy — Yingxia `CachedExportPresenter`
    /// (`DownloadsView.swift:27-71`) + `exportAction`
    /// (`MusicDownloadsView.swift:166-180`). The old code handed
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

/// A saved album or playlist as its cover, title and song count;
/// it opens the songs saved from it — Yingxia
/// `MusicDownloadedTile` (`App/MusicDownloadsView.swift:303-341`,
/// 36053c0): a 132pt cover (`:105`), title
/// `.subheadline.weight(.medium)`, "%lld songs" `.caption`
/// `.monospacedDigit` secondary, 7pt between the art and the
/// text, 2pt between the lines, the tile 132pt wide. The count
/// is the saved songs in the entry (`:307`). The corner radius
/// is `MusicArtwork`'s default (`MusicMiniPlayer.swift:36`):
/// max(4, 132 * 0.12) = 16.
private struct MusicDownloadedTile: View {
    let entry: DownloadedCollection
    let downloadsStore: DownloadsStore

    /// Songs saved from this collection.
    private var savedCount: Int {
        entry.trackIDs.filter { id in downloadsStore.tracks.contains { $0.id == id } }.count
    }

    var body: some View {
        let collection = entry.collection
        VStack(alignment: .leading, spacing: 7) {
            // (1.0.81) The collection's art from the saved cover
            // file when a song of it saved that address — Yingxia
            // `PosterLoader` (`App/GlassKit.swift:1471`).
            if let cover = collection.artworkURL {
                SavedCoverImage(remote: cover, local: downloadsStore.localArtworkURL(forCoverURL: cover)) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.secondary.opacity(0.2)
                }
                .frame(width: 132, height: 132)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                // Yingxia `MusicDownloadedTile`
                // (`App/MusicDownloadsView.swift:322`).
                .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
            } else {
                Image(systemName: collection.kind == .album ? "square.stack" : "music.note.list")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                    .frame(width: 132, height: 132)
                    .background(Color.secondary.opacity(0.2))
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(collection.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(String(format: L.string("home.tracksCount"), savedCount))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(width: 132, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// An album or playlist downloaded from its page: its saved
/// songs in their order with Play and Shuffle, the songs still
/// on their way, and Remove Download for all of it — Yingxia
/// `MusicDownloadedCollectionView`
/// (`App/MusicDownloadsView.swift:182-300`, 36053c0).
private struct MusicDownloadedCollectionView: View {
    let id: String
    let downloadsStore: DownloadsStore
    let player: PlayerViewModel
    let viewModel: AlohaViewModel
    @Environment(\.dismiss) private var dismiss
    /// Remove Download asks first — Yingxia `:238-243`.
    @State private var confirmsRemove = false
    /// The prepared export copy the share sheet reads (the
    /// downloads page's presenter shape).
    @State private var preparedExport: PreparedExport?
    @State private var isPreparingExport = false
    @State private var showExportFailed = false

    /// The record, if it is still there — Yingxia looks it up
    /// by id on every body (`:185`); a record removed while the
    /// page is open reads as no saved songs.
    private var entry: DownloadedCollection? {
        downloadsStore.collection(id: id)
    }

    /// The saved songs in the record's order — Yingxia `:194`:
    /// `items.filter { $0.status == .completed }.map(\.track)`.
    private var savedTracks: [PlaylistTrack] {
        guard let entry else { return [] }
        return entry.trackIDs.compactMap { trackID in
            downloadsStore.tracks.first { $0.id == trackID }
        }.map { playlistTrack(for: $0) }
    }

    /// The songs still on their way — Yingxia `:195`:
    /// `items.filter(\.isPending)`.
    private var pendingItems: [PendingDownload] {
        guard let entry, let queue = player.downloadQueue else { return [] }
        return queue.pending.filter { entry.trackIDs.contains($0.id) }
    }

    var body: some View {
        if let collection = entry?.collection {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    header(collection, savedTracks)
                        .padding(.bottom, 24)
                    if !pendingItems.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(pendingItems) { item in
                                if let queue = player.downloadQueue {
                                    MusicPendingRow(item: item, queue: queue, player: player)
                                }
                            }
                        }
                        .padding(.bottom, 12)
                    }
                    if !savedTracks.isEmpty {
                        ForEach(Array(savedTracks.enumerated()), id: \.element.id) { index, track in
                            MusicTrackRow(track: track, viewModel: viewModel,
                                          index: collection.kind == .album ? index : nil)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    player.playLocalTracks(savedTracks, at: index)
                                }
                                .contextMenu {
                                    // The downloads page's row menu
                                    // (Like, View Artist, Remove from
                                    // Cache, Export) — the same order
                                    // as Yingxia's `MusicTrackRow`
                                    // menu (`App/MusicView.swift:527-545`):
                                    // the download item sits after a
                                    // Divider, before Export. The
                                    // export item is Yingxia's
                                    // `exportAction` (`:288-300`).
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
                                    Divider()
                                    MusicDownloadMenuItems {
                                        removeDownload(track)
                                    }
                                    Button {
                                        share(track)
                                    } label: {
                                        Label(L.string("downloads.export"), systemImage: "square.and.arrow.up")
                                    }
                                }
                        }
                    }
                }
            }
            // Yingxia `pageContainer` (`GlassKit.swift:735-740`):
            // 16pt on all sides, content capped at 1240pt wide —
            // the collection page's shape (1.0.52).
            .padding(16)
            .frame(maxWidth: 1240)
            .frame(maxWidth: .infinity)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { ThemeBackdrop(settings: player.themeSettings) }
            .navigationTitle(collection.title)
            .navigationBarTitleDisplayMode(.inline)
            // (1.0.54) Yingxia `musicPlayerInset`: this page carries its own strip inset.
            .alohaPlayerInset(player: player, contentGap: 16)
            .toolbar {
                Button { confirmsRemove = true } label: {
                    Image(systemName: "trash")
                }
                .accessibilityLabel(L.string("downloads.removeFromCache"))
            }
            // Remove Download asks first — Yingxia `:242-243`:
            // the collection title with a destructive "Remove
            // from Cache" that removes the collection and pops
            // the page.
            .confirmationDialog(collection.title, isPresented: $confirmsRemove, titleVisibility: .visible) {
                Button(L.string("downloads.removeFromCache"), role: .destructive) { removeCollection() }
            }
            .sheet(item: $preparedExport) { export in
                ShareSheet(url: export.url)
                    .onDisappear {
                        export.cleanup()
                        preparedExport = nil
                    }
            }
            .alert(L.string("download.exportFailed"), isPresented: $showExportFailed) {
                Button(L.string("home.renameCancel"), role: .cancel) {}
            }
            // Yingxia's "Preparing to export…" card
            // (`DownloadsView.swift:116-128`): the downloads
            // page's overlay, same shape.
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
        } else {
            // No record reads as no saved songs — Yingxia
            // `:248-250`: the empty state on the theme canvas.
            emptyState(symbol: "arrow.down.circle", title: L.string("downloads.empty"),
                       message: nil, settings: player.themeSettings)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { ThemeBackdrop(settings: player.themeSettings) }
        }
    }

    /// The art row and the button row — Yingxia
    /// `MusicDownloadedCollectionView.header`
    /// (`App/MusicDownloadsView.swift:250-283`, 36053c0):
    /// 150pt art (`MusicLayout.header`, `MusicView.swift:343`),
    /// the kind word, title `.title2.bold` (at most 2 lines), a
    /// details line `.subheadline` (at most 2 lines: subtitle ·
    /// track count), then Play / Shuffle in a row spaced 10,
    /// `.fixedSize()`.
    private func header(_ collection: MusicCollection, _ tracks: [PlaylistTrack]) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 19.6) {
                // (1.0.81) The collection's art from the saved
                // cover file when a song of it saved that address
                // — Yingxia `PosterLoader`
                // (`App/GlassKit.swift:1471`).
                if let cover = collection.artworkURL {
                    SavedCoverImage(remote: cover, local: downloadsStore.localArtworkURL(forCoverURL: cover)) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.secondary.opacity(0.2)
                    }
                    .frame(width: 150, height: 150)
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                } else {
                    Image(systemName: collection.kind == .album ? "square.stack" : "music.note.list")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                        .frame(width: 150, height: 150)
                        .background(Color.secondary.opacity(0.2))
                        .clipShape(RoundedRectangle(cornerRadius: 18))
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(L.string(collection.kind == .album ? "collection.album" : "collection.playlist"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(player.themeAccent)
                    Text(collection.title)
                        .font(.title2.weight(.bold))
                        .lineLimit(2)
                    Text([collection.subtitle, String(format: L.string("home.tracksCount"), tracks.count)].compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            HStack(spacing: 10) {
                Group {
                    Button { player.playLocalTracks(tracks, at: 0) } label: {
                        ControlButtonLabel(title: L.string("collection.play"), systemImage: "play.fill")
                    }
                    .buttonStyle(GlassButtonStyle(prominent: true, tint: player.themeAccent))
                    Button { player.playLocalTracksShuffled(tracks) } label: {
                        ControlButtonLabel(title: L.string("collection.shuffle"), systemImage: "shuffle")
                    }
                    .buttonStyle(GlassButtonStyle())
                }
                .disabled(tracks.isEmpty)
            }
            .fixedSize()
        }
    }

    /// One saved song as a play track (the downloads page's
    /// helper, same shape: cover + album ride along so the mini
    /// bar / Now Playing get the cover).
    private func playlistTrack(for track: DownloadedTrack) -> PlaylistTrack {
        PlaylistTrack(videoId: track.id, title: track.title, artist: track.artist, durationSeconds: track.duration, coverURLString: track.coverURLString, album: track.album)
    }

    /// Remove one saved song from the cache — the same path as
    /// the downloads page's row menu (`MusicDownloadsView`'s
    /// `removeDownload`): stop its transfer, then delete the
    /// file; the store prunes the collections and the covers.
    /// The row here is a `PlaylistTrack`, so the saved record
    /// is looked up by id first, as `share` does.
    private func removeDownload(_ track: PlaylistTrack) {
        player.downloadQueue?.remove([track.videoId])
        if let saved = downloadsStore.tracks.first(where: { $0.id == track.videoId }) {
            try? downloadsStore.delete(saved)
        }
    }

    /// Remove this album/playlist with its songs, except those
    /// another saved one also keeps — Yingxia
    /// `MusicDownloadLibrary.remove(collection:)`
    /// (`Sources/TVCore/MusicDownloads.swift:150-156`).
    private func removeCollection() {
        guard let entry else { return }
        let doomed = downloadsStore.removeCollection(id: entry.id)
        if let queue = player.downloadQueue { queue.remove(doomed) }
        for trackID in doomed {
            if let track = downloadsStore.tracks.first(where: { $0.id == trackID }) {
                try? downloadsStore.delete(track)
            }
        }
        downloadsStore.refresh()
        dismiss()
    }

    /// Export a downloaded file (Yingxia `exportAction`,
    /// `App/MusicDownloadsView.swift:288-300`): only a finished
    /// file exports; the share sheet gets a prepared copy, never
    /// the cache file itself.
    private func share(_ track: PlaylistTrack) {
        guard !isPreparingExport,
              let saved = downloadsStore.tracks.first(where: { $0.id == track.videoId }) else { return }
        isPreparingExport = true
        Task {
            do {
                let prepared = try downloadsStore.prepareExport(
                    for: saved, untitled: L.string("downloads.exportUntitled"))
                isPreparingExport = false
                preparedExport = prepared
            } catch {
                isPreparingExport = false
                showExportFailed = true
            }
        }
    }
}

/// "Remove from Cache" for a saved song's menu — Yingxia
/// `MusicDownloadMenuItems` (`App/MusicDownloadsView.swift:485-503`,
/// 36053c0): a saved song's menu shows the destructive remove item
/// (trash) instead of Cache, and it removes at once — no
/// confirmation. It sits after a Divider and before Export, as in
/// Yingxia's `MusicTrackRow` menu (`App/MusicView.swift:527-545`).
/// Only the remove branch is ported: the rows on these two menus
/// are saved songs, so the Cache branch (`:498-500`) and the
/// source/local EmptyView branch (`:491-493`) never apply here —
/// a song still on its way lives in `MusicPendingRow` with its own
/// cancel, not in these lists.
/// The caller supplies the removal, because the two menus hold
/// different track types (`DownloadedTrack` on the main page,
/// `PlaylistTrack` on the collection page).
private struct MusicDownloadMenuItems: View {
    let remove: () -> Void

    var body: some View {
        Button(role: .destructive, action: remove) {
            Label(L.string("downloads.removeFromCache"), systemImage: "trash")
        }
    }
}

/// A song on its way: how far it got, or why it stopped, with
/// Retry and Cancel — Yingxia `MusicPendingRow`
/// (`App/MusicDownloadsView.swift:377-439`).
private struct MusicPendingRow: View {
    let item: PendingDownload
    let queue: DownloadQueue
    let player: PlayerViewModel

    var body: some View {
        HStack(spacing: 14) {
            // The same 48pt art as the saved rows (Yingxia
            // `MusicPendingRow`, `MusicDownloadsView.swift:396`:
            // `MusicArtwork(url: item.track.artwork, size:
            // MusicLayout.art)`).
            if let cover = item.track.coverURL {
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
                Text(item.track.title)
                    .font(.headline)
                    .lineLimit(1)
                Text(statusText)
                    .font(.subheadline)
                    .monospacedDigit()
                    .lineLimit(2)
                    .foregroundStyle(item.status == .failed
                        ? Color(red: 0.95, green: 0.38, blue: 0.42) // Yingxia `Brand.rose`
                        : Color.secondary)
            }
            Spacer(minLength: 8)
            if item.status == .failed {
                Button { queue.retry(item.id) } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.body.weight(.semibold))
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(L.string("player.retry"))
            } else {
                DownloadState(status: DownloadState.Status(item.status), fraction: item.fraction, accent: player.themeAccent)
            }
            Button { queue.remove([item.id]) } label: {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(L.string("downloads.cancelCaching"))
        }
        .padding(.vertical, 6)
    }

    /// Yingxia `MusicPendingRow.status`
    /// (`App/MusicDownloadsView.swift:424`).
    private var statusText: String {
        switch item.status {
        case .queued: L.string("downloads.waiting")
        case .paused: L.string("downloads.paused")
        case .downloading:
            if let expected = item.expected, expected > 0 {
                String(format: L.string("downloads.progressOf"),
                       ByteCountFormatter.string(fromByteCount: item.received, countStyle: .file),
                       ByteCountFormatter.string(fromByteCount: expected, countStyle: .file))
            } else {
                L.string("downloads.caching")
            }
        case .finishing: L.string("downloads.finishing")
        case .failed: item.failure ?? L.string("downloads.failed")
        }
    }
}

/// A download's state beside a song name: progress, waiting,
/// failed, or cached — Yingxia `DownloadState`
/// (`App/DownloadsView.swift:1468-1496`), over
/// `DownloadItem.Status` (completed / failed / downloading /
/// finishing / queued / paused). The ring is 13pt on iOS:
/// `DownloadState.size` is `DownloadMetrics.thumb > 60 ? 24 : 13`
/// (`:1473`) and the iOS thumb is 46 (`:548`). The pending rows
/// map from `PendingDownload.Status`; the saved rows are
/// completed.
private struct DownloadState: View {
    enum Status: Equatable {
        case completed, downloading, finishing, queued, paused, failed

        init(_ pending: PendingDownload.Status) {
            switch pending {
            case .queued: self = .queued
            case .paused: self = .paused
            case .downloading: self = .downloading
            case .finishing: self = .finishing
            case .failed: self = .failed
            }
        }
    }

    static var size: CGFloat { 13 }

    let status: Status
    let fraction: Double
    let accent: Color

    var body: some View {
        Group {
            switch status {
            case .completed:
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(accent)
                    .accessibilityLabel(L.string("downloads.cached"))
            case .failed:
                Image(systemName: "exclamationmark.circle")
                    .foregroundStyle(Color(red: 0.95, green: 0.38, blue: 0.42)) // Yingxia `Brand.rose`
                    .accessibilityLabel(L.string("downloads.failed"))
            case .downloading, .finishing:
                ZStack {
                    Circle().stroke(Color.primary.opacity(0.15), lineWidth: 2)
                    Circle().trim(from: 0, to: max(0.03, fraction))
                        .stroke(accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 13, height: 13)
                .accessibilityLabel(L.string("downloads.caching"))
            case .queued, .paused:
                Image(systemName: "arrow.down.circle")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(L.string("downloads.inQueue"))
            }
        }
        .font(.system(size: 13))
        .animation(.smooth, value: fraction)
    }
}

// MARK: - Share sheet

/// UIActivityViewController over one file URL.
/// (1.0.91) Module-internal, not private: the collection page's
/// export sheet (`MusicCollectionView`) uses it too.
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
