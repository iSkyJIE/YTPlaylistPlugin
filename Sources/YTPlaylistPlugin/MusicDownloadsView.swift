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
// (`MusicDownloadedCollectionView`, `:182-300`). Each row IS Yingxia's
// `MusicTrackRow` (`MusicView.swift:468-545`): the shared row with its
// 10-item menu, download slot and saved cover — the hand-built copy
// is gone in 1.0.92. No swipe to delete. Tapping a row plays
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
    /// Several saved songs at once (1.0.93) — Yingxia
    /// `MusicSongPicker(.downloads)`
    /// (`App/MusicDownloadsView.swift:13`, HEAD 1e1ac37): the
    /// header's Select button starts the edit mode, and the bar
    /// acts on the picked songs together.
    @State private var picker = MusicSongPicker(.downloads)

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

    /// Whether the saved-songs section gets its "Cached"/"Songs"
    /// header — Yingxia `MusicDownloadsView.list`
    /// (`App/MusicDownloadsView.swift:88-90`): only when saved
    /// songs exist AND there are songs on their way or shelves.
    private var showsSavedSectionHeader: Bool {
        !downloadsStore.tracks.isEmpty
            && (!(player.downloadQueue?.pending.isEmpty ?? true) || !downloadsStore.collections.isEmpty)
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
                        // (1.0.93) "Select" beside Delete — Yingxia
                        // `MusicDownloadsView.header`
                        // (`App/MusicDownloadsView.swift:165`, HEAD
                        // 1e1ac37): `if !tracks.isEmpty,
                        // !picker.active { MusicSelectButton(picker:
                        // picker).labelStyle(.iconOnly).controlButton()
                        // .help(L10n.text("Select")) }`. Hidden while
                        // picking: the bar's Done ends the mode
                        // instead. `GlassButtonStyle()` is Aloha's
                        // `.controlButton()`; the accessibility label
                        // is the iOS form of `.help`.
                        if !downloadsStore.tracks.isEmpty, !picker.active {
                            MusicSelectButton(picker: picker)
                                .labelStyle(.iconOnly)
                                .buttonStyle(GlassButtonStyle())
                                .accessibilityLabel(L.string("picker.select"))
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
                    // (`App/MusicDownloadsView.swift:88-90`): the
                    // header shows only when saved songs exist AND
                    // there are songs on their way or shelves; with
                    // saved songs alone there is no header — the
                    // songs follow the page header directly.
                    // (1.0.92: the old guard was `!saved.isEmpty`
                    // alone, so the title showed with saved songs
                    // alone — Jack's screenshot of Yingxia has no
                    // header there.)
                    if showsSavedSectionHeader {
                        Text(L.string(downloadsStore.collections.isEmpty ? "downloads.cached" : "downloads.songs"))
                            .font(.title2.bold())
                            .padding(.top, 24)
                            .padding(.bottom, 8)
                    }
                    ForEach(downloadsStore.tracks) { track in
                        // Yingxia `MusicDownloadsView.list`
                        // (`App/MusicDownloadsView.swift:88-91`): the
                        // saved table is the shared `MusicTrackRow`
                        // — the same row every other page uses —
                        // with its download slot on (every row here
                        // is a saved file) and its cover from the
                        // saved file first. (1.0.92: the hand-built
                        // copy of the row is gone — it had drifted
                        // from the shared row, and its activity
                        // mark missed the failure branch.)
                        // (1.0.93) The row takes the picker's edit
                        // mode — Yingxia `MusicDownloadsView.list`
                        // (`App/MusicDownloadsView.swift:96`, HEAD
                        // 1e1ac37): `MusicTrackRow(track: track,
                        // picker: picker, pickable: tracks, ...)`.
                        // A tap picks while the mode is on instead
                        // of playing (Yingxia `MusicTrackRow.row`,
                        // HEAD `App/MusicView.swift:591-593`), and
                        // the long-press menu stays shut while
                        // picking (on iOS Yingxia's picking branch
                        // of the row's context menu is empty).
                        let playlistTrack = playlistTrack(for: track)
                        MusicTrackRow(track: playlistTrack, viewModel: viewModel,
                                      downloadedMark: true,
                                      localCoverURL: downloadsStore.localArtworkURL(for: track),
                                      picker: picker, pickable: cachedTracks)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if picker.active {
                                    picker.toggle(playlistTrack)
                                } else {
                                    play(track)
                                }
                            }
                            .contextMenu {
                                if !picker.active {
                                    MusicDownloadTrackMenu(
                                        track: playlistTrack,
                                        viewModel: viewModel,
                                        player: player,
                                        downloadsStore: downloadsStore,
                                        play: { play(track) },
                                        remove: { removeDownload(track) },
                                        share: { share(track) }
                                    )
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
        // (1.0.93) The edit mode's bar while the picker is active —
        // Yingxia `.musicPickerBar(picker, tracks: tracks)`
        // (`App/MusicDownloadsView.swift:36`, HEAD 1e1ac37): pinned
        // to the bottom of the page. The mini-player inset above
        // stays: the two bottom insets stack, bar at the very bottom.
        .musicPickerBar(picker, tracks: cachedTracks, viewModel: viewModel, player: player, downloadsStore: downloadsStore)
        // Yingxia `.task { library.forgetMissing() }`
        // (`App/MusicDownloadsView.swift:29`): entries whose file
        // is gone are dropped on appear — `refresh()` is that
        // load (`Sources/TVCore/MusicDownloads.swift:159`,
        // `:341-372`): it drops missing-file entries, rewrites
        // the index, sorts newest first, and prunes collections.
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
    /// (1.0.93) The source rides along too: the winning route's
    /// platform (`DownloadedTrack.candidate`, recorded at download
    /// time) is the song's catalog identity. Without it the track
    /// reads as YouTube (a nil source decodes as `.youtube`) and
    /// `MusicAlbumLookup.canLook` — which needs a catalog source —
    /// never holds, so the row menu lost Go to Album (Jack
    /// 2026-12-10 05:14 HST: the menu showed 8 items and no
    /// 查看专辑). Entries saved before 1.0.90 record no candidate,
    /// so their source stays nil; the menu shows the album item for
    /// those on the album name alone (see `MusicDownloadTrackMenu`).
    private func playlistTrack(for track: DownloadedTrack) -> PlaylistTrack {
        PlaylistTrack(videoId: track.id, title: track.title, artist: track.artist, durationSeconds: track.duration, coverURLString: track.coverURLString, source: track.candidate?.platform.flatMap { playlistSource(for: $0) }, album: track.album)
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

/// The `PlaylistSource` a download route's platform maps to — the
/// same mapping as `LXMusicProvider.platformSource` (`.ext` has no
/// `PlaylistSource`). A saved song's winning route platform is its
/// catalog identity (`DownloadedTrack.candidate`).
fileprivate func playlistSource(for platform: MusicPlatform) -> PlaylistSource? {
    switch platform {
    case .qq: return .qq
    case .netease: return .netease
    case .kuwo: return .kuwo
    case .migu: return .migu
    case .ext, .server, .local: return nil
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
                            // Yingxia `MusicDownloadedCollectionView`
                            // (`App/MusicDownloadsView.swift:217-218`):
                            // the shared `MusicTrackRow`, with its
                            // download slot on (every row here is a
                            // saved file) and its cover from the
                            // saved file first.
                            MusicTrackRow(track: track, viewModel: viewModel,
                                          index: collection.kind == .album ? index : nil,
                                          downloadedMark: true,
                                          localCoverURL: downloadsStore.localArtworkURL(for: track))
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    player.playLocalTracks(savedTracks, at: index)
                                }
                                .contextMenu {
                                    MusicDownloadTrackMenu(
                                        track: track,
                                        viewModel: viewModel,
                                        player: player,
                                        downloadsStore: downloadsStore,
                                        play: { player.playLocalTracks(savedTracks, at: index) },
                                        remove: { removeDownload(track) },
                                        share: { share(track) }
                                    )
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
    /// bar / Now Playing get the cover). (1.0.93) The source rides
    /// along too, from the winning route's platform — see the
    /// downloads page's `playlistTrack(for:)` note.
    private func playlistTrack(for track: DownloadedTrack) -> PlaylistTrack {
        PlaylistTrack(videoId: track.id, title: track.title, artist: track.artist, durationSeconds: track.duration, coverURLString: track.coverURLString, source: track.candidate?.platform.flatMap { playlistSource(for: $0) }, album: track.album)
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

/// The song-row menu for pages whose rows can be downloaded and
/// exported — Yingxia `MusicTrackRow`'s menu
/// (`App/MusicView.swift:527-545`, 36053c0), in Yingxia's order:
/// Like, Play Next, Add to Up Next, Add to Playlist, Go to Artist,
/// Go to Album, Play MV, Divider, the download item, Export.
/// One struct for all three call sites (the collection page, the
/// cached-songs table, the downloaded-collection page) so the menus
/// cannot drift apart again — the cached pages had hand-written
/// 5-item menus here until 1.0.92 (Jack 2026-12-10 04:26 HST:
/// "菜单都不一样"), while Yingxia's cached page renders the same
/// shared `MusicTrackRow` (`App/MusicDownloadsView.swift:89`,
/// `:217-218`). Icons are Yingxia's: Add to Playlist
/// `text.badge.plus` (`MusicPlaylistMenu`,
/// `App/MusicPlaylistViews.swift`), Go to Artist `music.mic`
/// (`MusicArtistMenu`, `App/MusicView.swift:560-584`), Go to Album
/// `square.stack` (`MusicAlbumMenu`, `:586-605`), Play MV
/// `music.note.tv` (`MusicVideoMenuItem`,
/// `App/MusicVideoViews.swift`), Cache `arrow.down.circle`
/// (`MusicDownloadMenuItems`, `App/MusicDownloadsView.swift:485-503`).
/// The download item is Yingxia's record rule (`:485-503`): all
/// tracks have records but not all completed -> Cancel Caching;
/// all completed -> Remove from Cache; else Cache. Export is
/// Yingxia's `exportAction` (`:288-300`): only a finished (saved)
/// file exports. The conditional history/playlist removals of
/// `MusicView.swift:527-545` are nil here, so the menu is exactly
/// these 10 items. The caller supplies play (for Play MV), remove
/// and share, because the three pages hold different track types
/// and play paths.
struct MusicDownloadTrackMenu: View {
    let track: PlaylistTrack
    let viewModel: AlohaViewModel
    let player: PlayerViewModel
    let downloadsStore: DownloadsStore
    /// Play this track, in its own list.
    let play: () -> Void
    /// Remove from cache, or cancel a download on its way.
    let remove: () -> Void
    /// Export the finished file.
    let share: () -> Void

    var body: some View {
        Button {
            Task { await viewModel.toggleLike(track: track) }
        } label: {
            Label(
                L.string(viewModel.isLikedSync(track: track) ? "favorites.unlike" : "favorites.like"),
                systemImage: viewModel.isLikedSync(track: track) ? "heart.slash" : "heart")
        }
        Button {
            player.playNext(track: track)
        } label: {
            Label(L.string("search.playNext"), systemImage: "text.line.first.and.arrowtriangle.forward")
        }
        Button {
            player.enqueue(track: track)
        } label: {
            Label(L.string("search.enqueue"), systemImage: "text.line.last.and.arrowtriangle.forward")
        }
        // (1.0.93) Add to Playlist is a submenu, not a sheet button
        // — Yingxia `MusicPlaylistMenu`
        // (`App/MusicPlaylistViews.swift:37-52`, 36053c0): a `Menu`
        // of New Playlist plus the playlists, so the row shows the
        // `>` chevron Jack's Yingxia screenshot has. The old button
        // set `viewModel.addToPlaylistTrack` and opened the
        // `AddToPlaylistSheet`; the sheet stays for the other pages'
        // menus (`TrackRowMenu`), which still use it.
        MusicPlaylistMenu(tracks: [track], viewModel: viewModel)
        if let artist = track.displayArtist {
            Button {
                viewModel.artistDestination = artist
            } label: {
                Label(L.string("artist.viewArtist"), systemImage: "music.mic")
            }
        }
        // (1.0.93) Go to Album shows whenever the song names its
        // album, not only when `canLook` holds. `canLook` needs a
        // catalog source, and a song saved before 1.0.90 records no
        // candidate, so its source is nil and `canLook` is false —
        // that is how the item went missing from this menu (Jack
        // 2026-12-10 05:14 HST). Yingxia's `MusicAlbumMenu`
        // (`App/MusicView.swift:586-599`, 36053c0) shows the item
        // whenever `canLook` holds, and Yingxia's `canLook`
        // (`Sources/TVCore/MusicCollections.swift:90`) is
        // `track.source == nil` — the TVBox-episode check, not a
        // catalog check. The tap still works for a sourceless song:
        // `MusicAlbumLookup.find` falls back to searching QQ/NetEase
        // albums by the album name + artist (see its 1.0.93 note).
        if MusicAlbumLookup.canLook(track) || !(track.album ?? "").isEmpty {
            Button {
                Task { await viewModel.openAlbum(for: track) }
            } label: {
                Label(L.string("collection.viewAlbum"), systemImage: "square.stack")
            }
        }
        Button {
            playMusicVideo()
        } label: {
            Label(L.string("search.playMV"), systemImage: "music.note.tv")
        }
        Divider()
        // The download item — Yingxia `MusicDownloadMenuItems`
        // (`App/MusicDownloadsView.swift:485-503`): the check is the
        // saved record plus the queue, not `localFileURL`: a legacy
        // entry with no recorded probe still shows Remove, and
        // tapping Cache on a saved song never re-enqueues it.
        let isSaved = downloadsStore.tracks.contains(where: { $0.id == track.videoId })
        let pendingItem = player.downloadQueue?.item(id: track.videoId)
        // (1.0.93) Own tracks: a server song caches its stream
        // like any other song — Cache / Remove below work on the
        // stream, at original quality (see `downloadSource`). A
        // local file is not a cache entry, so it has NO Cache item
        // at all. A local row can only be here as a legacy entry
        // (a local download fails since 1.0.93, before any record
        // is written); its Remove drops the row and the store's
        // copy, and NEVER the listener's file: `DownloadsStore.save`
        // copies bytes into its own directory, `fileName(for:)`
        // sanitizes the id to one file name under it, and `delete`
        // only removes under that directory — the file in the
        // listener's folder is never the target.
        let isLocalOwn = track.catalogIDs?[.local] != nil
            || downloadsStore.tracks.first(where: { $0.id == track.videoId })?.candidate?.platform == .local
        if isSaved && pendingItem == nil {
            Button(role: .destructive, action: remove) {
                Label(L.string("downloads.removeFromCache"), systemImage: "trash")
            }
        } else if isSaved || pendingItem != nil {
            Button(role: .destructive, action: remove) {
                Label(L.string("downloads.cancelCaching"), systemImage: "trash")
            }
        } else if !isLocalOwn {
            Button {
                Task { await player.download(track: track) }
            } label: {
                Label(L.string("search.download"), systemImage: "arrow.down.circle")
            }
        }
        // Export — Yingxia `exportAction`
        // (`App/MusicDownloadsView.swift:288-300`): only a finished
        // (saved) file exports.
        if isSaved {
            Button(action: share) {
                Label(L.string("downloads.export"), systemImage: "square.and.arrow.up")
            }
        }
    }

    /// Play a row's MV (same pattern as the search page): the
    /// player only plays the MV of the current track, so a
    /// non-playing row starts playing first and its MV opens once
    /// the track is current.
    private func playMusicVideo() {
        if player.currentTrack?.videoId == track.videoId {
            player.openMusicVideo()
            return
        }
        play()
        Task {
            try? await Task.sleep(for: .milliseconds(800))
            if player.currentTrack?.videoId == track.videoId {
                player.openMusicVideo()
            }
        }
    }
}

/// "Add to Playlist" in a song's menu: New Playlist, which makes one holding the songs, then the
/// playlists — Yingxia `MusicPlaylistMenu` (`App/MusicPlaylistViews.swift:37-52`, 36053c0).
/// `viewModel` is passed in: Yingxia reads its `Store` from the environment; this plugin passes
/// its view model explicitly, as every menu here does.
/// - `excluding`: a playlist to leave out — Yingxia HEAD passes the playlist whose own page the
///   picker is on (`App/MusicSongPicker.swift`, `MusicPickerActions`); the cached page passes nil.
/// - `done`: called after a successful add — Yingxia HEAD passes `picker.end`, so the edit mode
///   closes once the picked songs land in a playlist.
/// - The "Move to…" form (`moving:` in Yingxia HEAD) is not ported: it only exists for the
///   playlist context, which this page never uses.
/// - New Playlist's name: Yingxia creates with an empty name and the "Untitled Playlist" fallback
///   (`store.playlists.create(name: "", fallback: ...)`); Aloha names the new list after the song,
///   as its `AddToPlaylistSheet` already does for a single track — the multi-track bar case takes
///   the "Untitled Playlist" fallback instead.
struct MusicPlaylistMenu: View {
    let tracks: [PlaylistTrack]
    let viewModel: AlohaViewModel
    var excluding: String? = nil
    var done: (() -> Void)? = nil

    var body: some View {
        Menu {
            Button {
                Task {
                    let title = tracks.count == 1
                        ? (tracks.first?.title ?? L.string("playlist.untitled"))
                        : L.string("playlist.untitled")
                    if await viewModel.saveSourcedPlaylist(title: title, tracks: tracks) {
                        done?()
                    }
                }
            } label: {
                Label(L.string("search.newPlaylist"), systemImage: "plus")
            }
            ForEach(viewModel.playlists.filter { $0.playlistId != excluding }) { playlist in
                Button {
                    Task {
                        var ok = true
                        for track in tracks {
                            ok = await viewModel.addTrack(track, to: playlist) && ok
                        }
                        if ok { done?() }
                    }
                } label: {
                    Label(playlist.displayTitle, systemImage: "music.note.list")
                }
            }
        } label: {
            Label(L.string("search.addToPlaylist"), systemImage: "text.badge.plus")
        }
    }
}

// MARK: - Song picker (several saved songs at once)

/// The songs picked on one list, and what the list is, which decides what Remove means —
/// Yingxia `MusicSongPicker` (`App/MusicSongPicker.swift:9-42`, HEAD 1e1ac37), with
/// `PlaylistTrack` in place of Yingxia's `MusicTrack` (its `id` is the track id, as
/// `PlaylistTrack.id` is the `videoId`). Only the `.downloads` context is constructed on
/// this page; the other cases are Yingxia's enum, kept whole.
@MainActor @Observable final class MusicSongPicker {
    enum Context: Equatable {
        /// One of the listener's playlists: Remove takes songs out of it, and they can move to another.
        case playlist(String)
        /// Liked Songs: Remove unlikes them.
        case liked
        /// Cached Songs: Remove deletes the saved copies.
        case downloads
        /// Search results, an album, a catalog's playlist or chart, an artist's songs: nothing to remove.
        case list
    }

    let context: Context
    private(set) var active = false
    private(set) var ids: Set<String> = []

    init(_ context: Context) { self.context = context }

    func begin() { ids = []; active = true }
    func end() { active = false; ids = [] }
    func toggle(_ track: PlaylistTrack) { if ids.contains(track.videoId) { ids.remove(track.videoId) } else { ids.insert(track.videoId) } }
    func contains(_ track: PlaylistTrack) -> Bool { ids.contains(track.videoId) }
    func selectAll(_ tracks: [PlaylistTrack]) { ids = Set(tracks.map(\.videoId)) }
    /// The picked songs in the list's order, once each.
    func picked(_ tracks: [PlaylistTrack]) -> [PlaylistTrack] {
        var seen = Set<String>()
        return tracks.filter { ids.contains($0.videoId) && seen.insert($0.videoId).inserted }
    }
    /// Songs picked that left the list (removed elsewhere) no longer count.
    func keep(_ tracks: [PlaylistTrack]) {
        let present = Set(tracks.map(\.videoId))
        if !ids.isSubset(of: present) { ids.formIntersection(present) }
    }
}

/// "Select" in a list's header: starts its edit mode — Yingxia `MusicSelectButton`
/// (`App/MusicSongPicker.swift:45-54`, HEAD 1e1ac37).
struct MusicSelectButton: View {
    let picker: MusicSongPicker

    var body: some View {
        Button { withAnimation(.smooth(duration: 0.2)) { picker.begin() } } label: {
            Label(L.string("picker.select"), systemImage: "checkmark.circle")
        }
        .accessibilityIdentifier("music.select")
    }
}

/// The round check in front of a row in edit mode — Yingxia `MusicPickMark`
/// (`App/MusicSongPicker.swift:56-66`, HEAD 1e1ac37). 22pt on iOS (`MusicLayout.pickMark`,
/// `App/MusicView.swift:421`). The accent is passed in: Yingxia uses `Brand.accent`; Aloha's
/// accent is the theme accent.
struct MusicPickMark: View {
    let on: Bool
    let accent: Color

    var body: some View {
        Image(systemName: on ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 22, weight: .regular))
            .foregroundStyle(on ? AnyShapeStyle(accent) : AnyShapeStyle(.tertiary))
            .contentTransition(.symbolEffect(.replace))
            .accessibilityHidden(true)
    }
}

/// What can be done with the picked songs, as buttons and menus: the bar's actions — Yingxia
/// `MusicPickerActions` (`App/MusicSongPicker.swift:68-147`, HEAD 1e1ac37), downloads context
/// only. The playlist-context branches (Move, Remove from Playlist) and the liked-context
/// branch (Unlike) are not ported: this page's picker is always `.downloads`, so they can
/// never run here. `viewModel`/`player`/`downloadsStore` are passed in — Yingxia reads its
/// `Store` from the environment; this plugin passes its objects explicitly, as every view
/// here does.
struct MusicPickerActions: View {
    let picker: MusicSongPicker
    /// The list's songs in its order.
    let tracks: [PlaylistTrack]
    let viewModel: AlohaViewModel
    let player: PlayerViewModel
    let downloadsStore: DownloadsStore

    var body: some View {
        let picked = picker.picked(tracks)
        let none = picked.isEmpty
        Group {
            MusicPlaylistMenu(tracks: picked, viewModel: viewModel, done: { picker.end() })
                .disabled(none)
            Button { player.enqueue(tracks: picked); picker.end() } label: {
                Label(L.string("search.enqueue"), systemImage: "text.line.last.and.arrowtriangle.forward")
            }
            .disabled(none)
            // In a playlist the bar has Move and Remove too, so Like waits in More: five fit
            // across a phone. This page is the downloads context, so Like is a top-level action
            // (Yingxia `:107-108`).
            like(picked)
            remove(picked)
            Menu {
                Button { player.playNext(tracks: picked); picker.end() } label: {
                    Label(L.string("search.playNext"), systemImage: "text.line.first.and.arrowtriangle.forward")
                }
                // (Yingxia `:120`) The download items are skipped for the downloads context:
                // these songs are already saved.
            } label: {
                Label(L.string("player.more"), systemImage: "ellipsis.circle")
            }
            .disabled(none)
        }
    }

    /// Like for the picked songs, or Unlike when every one of them is liked already
    /// (Yingxia `:124-135`).
    private func like(_ picked: [PlaylistTrack]) -> some View {
        let allLiked = !picked.isEmpty && picked.allSatisfy { viewModel.isLikedSync(track: $0) }
        return Button {
            Task {
                if allLiked {
                    for track in picked { await viewModel.toggleLike(track: track) }
                } else {
                    // Yingxia likes every picked song; a toggle would unlike the ones already
                    // liked, so only the unliked ones are toggled.
                    for track in picked where !viewModel.isLikedSync(track: track) {
                        await viewModel.toggleLike(track: track)
                    }
                }
                picker.end()
            }
        } label: {
            Label(L.string(allLiked ? "favorites.unlike" : "favorites.like"), systemImage: allLiked ? "heart.slash" : "heart")
        }
        .disabled(picked.isEmpty)
    }

    /// Delete the picked saved copies (Yingxia `:138-146`, downloads case): a menu asks once
    /// more — deleting saved copies can't be undone. Not a dialog: one on a pushed page hangs
    /// tvOS 27 (Yingxia `:140-141`). The same path as the row menu's remove: stop the
    /// transfer, then delete the file.
    private func remove(_ picked: [PlaylistTrack]) -> some View {
        Menu {
            Button(role: .destructive) {
                let ids = picked.map(\.videoId)
                player.downloadQueue?.remove(ids)
                for id in ids {
                    if let saved = downloadsStore.tracks.first(where: { $0.id == id }) {
                        try? downloadsStore.delete(saved)
                    }
                }
                picker.end()
            } label: {
                Label(picked.count == 1 ? L.string("picker.deleteSong") : String(format: L.string("picker.deleteSongs"), picked.count), systemImage: "trash")
            }
        } label: { Label(L.string("home.delete"), systemImage: "trash") }
        .disabled(picked.isEmpty)
    }
}

/// The bar a list shows in edit mode: how many are picked, Select All, Done, and the actions.
/// Along the bottom on iPhone and iPad — Yingxia `MusicPickerBar`
/// (`App/MusicSongPicker.swift:150-213`, HEAD 1e1ac37), iOS branch only: the tvOS branch (bar
/// at the head of the list) and the macOS branch (bar at the top) are not ported — this plugin
/// builds for iOS only. 16pt horizontal padding is `Layout.gutter` on iOS (Yingxia
/// `GlassKit.swift:627`); 560pt is Yingxia's cap.
struct MusicPickerBar: View {
    let picker: MusicSongPicker
    let tracks: [PlaylistTrack]
    let viewModel: AlohaViewModel
    let player: PlayerViewModel
    let downloadsStore: DownloadsStore

    var body: some View {
        let count = picker.picked(tracks).count
        let all = count == Set(tracks.map(\.id)).count && count > 0
        VStack(spacing: 6) {
            HStack(spacing: 12) {
                Button { all ? picker.selectAll([]) : picker.selectAll(tracks) } label: { Text(L.string(all ? "picker.deselectAll" : "picker.selectAll")) }
                    .buttonStyle(.plain)
                Spacer(minLength: 8)
                Text(String(format: L.string("picker.selected"), count)).font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(1)
                Spacer(minLength: 8)
                Button { withAnimation(.smooth(duration: 0.2)) { picker.end() } } label: { Text(L.string("videoplayer.done")).fontWeight(.semibold) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("music.select.done")
            }
            .font(.subheadline)
            .frame(height: 30)
            HStack(spacing: 0) {
                MusicPickerActions(picker: picker, tracks: tracks, viewModel: viewModel, player: player, downloadsStore: downloadsStore)
                    .labelStyle(MusicPickerLabelStyle())
                    .buttonStyle(.plain)
                    .menuStyle(.button)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .glassSurface(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .frame(maxWidth: 560)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// An action in the bar: its symbol over a short name, each taking an equal share of the width —
/// Yingxia `MusicPickerLabelStyle` (`App/MusicSongPicker.swift:217-231`, HEAD 1e1ac37), iOS only.
private struct MusicPickerLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 3) {
            configuration.icon.font(.system(size: 17, weight: .medium)).frame(height: 22)
            configuration.title.font(.caption2).lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.85)
                .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(.rect)
    }
}

extension View {
    /// The edit mode's bar, while `picker` is active: pinned to the bottom of the page on iPhone
    /// and iPad — Yingxia `.musicPickerBar` (`App/MusicSongPicker.swift:234-268`, HEAD 1e1ac37),
    /// iOS branch only (the macOS top-bar and tvOS no-op branches are not ported — this plugin
    /// builds for iOS only). `viewModel`/`player`/`downloadsStore` are passed in: Yingxia reads
    /// its `Store` from the environment; this plugin passes its objects explicitly.
    @ViewBuilder func musicPickerBar(_ picker: MusicSongPicker, tracks: [PlaylistTrack], viewModel: AlohaViewModel, player: PlayerViewModel, downloadsStore: DownloadsStore) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            if picker.active { MusicPickerBar(picker: picker, tracks: tracks, viewModel: viewModel, player: player, downloadsStore: downloadsStore) }
        }
        .onChange(of: tracks.map(\.id)) { picker.keep(tracks) }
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
/// completed. (1.0.92) Module-internal, not private: the shared
/// `MusicTrackRow` draws the slot too.
struct DownloadState: View {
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
