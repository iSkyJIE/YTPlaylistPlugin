import SwiftUI

// MARK: - Browse shelves (Yingxia UI spec §1, 1.0.9)
//
// Charts, recommended playlists and new albums from the QQ and
// NetEase catalogs, merged into shared rows (Yingxia's
// MusicBrowse.merge: shelves with the same id from different
// catalogs show as one row, items taking turns). A catalog that
// fails only drops its shelves — the page never fails as a whole.
// The shelves live in the module-shared `MusicBrowseModel`
// (`AlohaViewModel.browseModel`, Yingxia `Store.musicBrowse`,
// `App/Store.swift:17`), not in this view's `@State` — before
// 1.0.74 they did, so a tab switch, a scroll-away or a
// search-and-clear rebuilt the view, dropped the shelves and
// re-fetched everything (Jack 2026-12-09 09:34 HST). Tapping a
// card opens the collection page; the card style matches the home
// shelf.
//
// `MusicBrowseShelves` is the embeddable piece: the home page
// renders it inline, and `MusicBrowseView` (the full page) wraps
// it. Both share the one model, so the shelves load once and stay.

/// Group order on the page: charts, recommended playlists, new
/// albums, then any further chart groups.
private let browseGroupOrder = [
    MusicBrowse.charts, MusicBrowse.playlists, MusicBrowse.albums, MusicBrowse.moreCharts,
]

private func browseGroupIndex(_ id: String) -> Int {
    browseGroupOrder.firstIndex(of: id) ?? browseGroupOrder.count
}

struct MusicBrowseView: View {
    @ObservedObject var viewModel: AlohaViewModel

    var body: some View {
        ScrollView {
            MusicBrowseShelves(
                sections: viewModel.browseModel.sections,
                loading: viewModel.browseModel.loading,
                incomplete: viewModel.browseModel.incomplete,
                likedCollectionIDs: Set(viewModel.favorites.collections.map(\.id)),
                viewModel: viewModel,
                onRetry: { Task { await viewModel.browseModel.load(bypassBackoff: true) } },
                onToggleLike: { collection in Task { await viewModel.toggleLike(collection: collection) } })
            .equatable()
                // Yingxia `pageContainer` (`GlassKit.swift:735-740`):
                // 16pt on all sides, content capped at 1240pt wide
                // (was 16 horizontal / 12 vertical, uncapped).
                .padding(16)
                .frame(maxWidth: 1240)
        }
        // The theme canvas (1.0.35, Yingxia `screenBackdrop`).
        // The frame is Yingxia's `screenBackdrop` itself, which
        // sizes the canvas to the whole page (1.0.37).
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ThemeBackdrop(settings: viewModel.settingsStore.settings) }
        .navigationTitle(L.string("browse.title"))
        .navigationBarTitleDisplayMode(.inline)
        // (1.0.54) Yingxia `musicPlayerInset`: this page carries its own strip inset.
        .alohaPlayerInset(player: viewModel.player)
    }
}

/// The shelves themselves: one group after another (28pt apart).
/// Each group is a title row (title .title3.bold + grey chevron,
/// opening the whole group as a grid page) over a horizontal strip
/// of 148pt cards, 14pt apart, 8pt under the title.
///
/// The data lives in the shared `MusicBrowseModel` (Yingxia
/// `MusicBrowseModel`, `Sources/TVCore/MusicBrowse.swift:72`);
/// this view receives its values (1.0.117, see the stored
/// properties). `gridSection` stays view-local: it is
/// transient navigation state, not shelf data.
struct MusicBrowseShelves: View, Equatable {
    // (1.0.117) Values in, Yingxia's form: its shelves take
    // `let sections` (`App/MusicMacBrowse.swift:146-147` at
    // HEAD 774e02b) and per-property observation means an
    // unchanged input never recomputes the shelf subtree.
    // Aloha's view model is a whole-model ObservableObject, so
    // the equivalent is value inputs plus Equatable: a tap
    // that republishes the view model (Continue card leaving,
    // history reorder) reaches here with the same sections /
    // loading / incomplete / liked set and the body is skipped
    // instead of rebuilding the one ~700pt shelf block. The
    // shelves stay one VStack, exactly as Yingxia's
    // (`App/MusicMacBrowse.swift:163-165`) — Jack declined
    // splitting them (2026-12-11 01:52 HST).
    let sections: [MusicBrowseSection]
    let loading: Bool
    let incomplete: Bool
    let likedCollectionIDs: Set<String>
    /// Destination pages only; never read for shelf content,
    /// and excluded from equality below.
    let viewModel: AlohaViewModel
    let onRetry: () -> Void
    let onToggleLike: (MusicCollection) -> Void
    @State private var gridSection: MusicBrowseSection?

    static func == (lhs: MusicBrowseShelves, rhs: MusicBrowseShelves) -> Bool {
        lhs.sections == rhs.sections
            && lhs.loading == rhs.loading
            && lhs.incomplete == rhs.incomplete
            && lhs.likedCollectionIDs == rhs.likedCollectionIDs
    }

    /// Sections in display order: charts → recommended playlists →
    /// new albums → anything else the catalogs sent.
    private var orderedSections: [MusicBrowseSection] {
        sections.sorted { browseGroupIndex($0.id) < browseGroupIndex($1.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            if loading, sections.isEmpty {
                // Yingxia `App/MusicView.swift:476-477`: a bare
                // `ProgressView` with 60pt vertical padding, no
                // label text. (1.0.98 G12)
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 60)
            }
            ForEach(orderedSections) { section in
                VStack(alignment: .leading, spacing: 8) {
                    // Yingxia `MusicSectionLink` (`MusicMacBrowse.swift:80`): HStack spacing 5, title
                    // `.title3` bold, chevron `.subheadline` bold secondary, plain button, header trait.
                    Button {
                        gridSection = section
                    } label: {
                        HStack(spacing: 5) {
                            Text(shelfTitle(section.id))
                                .font(.title3.bold())
                            Image(systemName: "chevron.right")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(.isHeader)
                    ScrollStrip {
                        // (1.0.121) Eager `HStack`, the same
                        // construction as the home "My Playlists"
                        // shelf (`AlohaHomeView.playlistsShelf`),
                        // which never blanks on Jack's device.
                        // This strip was `LazyHStack` (Yingxia
                        // iOS, `MusicMacBrowse.swift`), but
                        // Yingxia's whole home is one LazyVStack
                        // child that never unloads, so its lazy
                        // strip never re-materializes; Aloha's
                        // shelf block is its own LazyVStack child
                        // and rebuilds when the page shrinks on
                        // tap (Continue card leaving, mini-bar
                        // inset), and the inner lazy cards
                        // materialized late — headers drawn,
                        // strips blank (Jack's screenshot,
                        // 2026-12-11 02:48 HST). Jack approved
                        // this deviation 2026-12-11 02:52 HST;
                        // Yingxia's Mac tiles are likewise eager
                        // (`HStack` + `prefix(24)`), though no
                        // cap is applied here, matching My
                        // Playlists.
                        HStack(alignment: .top, spacing: 14) {
                            ForEach(section.collections) { collection in
                                NavigationLink {
                                    MusicCollectionView(collection: collection, viewModel: viewModel)
                                } label: {
                                    CollectionCard(collection: collection, width: 148)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button {
                                        onToggleLike(collection)
                                    } label: {
                                        Label(
                                            L.string(likedCollectionIDs.contains(collection.id) ? "favorites.unlike" : "favorites.like"),
                                            systemImage: likedCollectionIDs.contains(collection.id) ? "heart.slash" : "heart")
                                    }
                                }
                            }
                        }
                    }
                }
            }
            if incomplete, !loading {
                // Yingxia `App/MusicView.swift:478-493`: one
                // full-width "Some lists couldn't load. Try again."
                // label (with its retry action) whenever
                // `browse.incomplete && !browse.loading` — not a
                // small footnote plus a separate retry button.
                // (1.0.98 G11; `browse.partialFailed` is Yingxia's
                // exact label text.) Placed after the shelves, as
                // in Yingxia — the shown shelves stay above it.
                Button {
                    // Yingxia `MusicView.swift:753-755`: the retry
                    // is a plain `load()` — it re-asks only the
                    // catalogs whose shelves are missing, the
                    // shown shelves stay. (1.0.87: the button is
                    // an explicit retry, so it bypasses the
                    // five-minute failure backoff.)
                    onRetry()
                } label: {
                    Label(L.string("browse.partialFailed"), systemImage: "arrow.clockwise")
                        .font(.subheadline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
                .padding(.bottom, 20)
            } else if sections.isEmpty, !loading {
                Text(L.string("browse.empty"))
                    .foregroundStyle(.secondary)
            }
        }
        .navigationDestination(isPresented: Binding(
            get: { gridSection != nil },
            set: { if !$0 { gridSection = nil } }
        )) {
            if let section = gridSection {
                MusicCollectionsPage(section: section, viewModel: viewModel)
            }
        }
        // (1.0.87) No `.task` here any more: the load lives on the
        // home page itself (Yingxia `App/MusicView.swift:266`,
        // `.task(id: search.query.isEmpty)` on the whole page), so
        // scrolling never restarts it. Hanging it on this shelf
        // view meant every scroll-away, tab switch and
        // search-and-clear rebuilt the view, restarted the task
        // and re-asked the failed catalogs (now also gated by the
        // five-minute backoff in `MusicBrowseModel.load`).
    }

    /// Shelf title from the shelf id. Written out as a switch so
    /// every key is a literal `L.string` call (check-project.py
    /// verifies literal keys only — never build a key by
    /// interpolation).
    private func shelfTitle(_ id: String) -> String {
        switch id {
        case MusicBrowse.charts: return L.string("browse.shelf.charts")
        case MusicBrowse.playlists: return L.string("browse.shelf.playlists")
        case MusicBrowse.albums: return L.string("browse.shelf.albums")
        default: return L.string("browse.shelf.moreCharts")
        }
    }
}

// MARK: - Whole-group grid page

/// One shelf as a grid: Yingxia's adaptive grid of the same
/// 148pt-style cards, opening the collection page on tap.
/// Reached from a shelf's title row.
struct MusicCollectionsPage: View {
    let section: MusicBrowseSection
    @ObservedObject var viewModel: AlohaViewModel

    var body: some View {
        // Yingxia `MusicCollectionsPage` (`MusicMacBrowse.swift:180`): an adaptive grid (minimum the
        // 148pt cover, maximum 1.35×), 20pt between columns, 24pt between rows, page gutter 16 — so a
        // wide canvas shows more columns instead of two stretched ones. (1.0.40: two fixed flexible
        // columns with a GeometryReader-computed width.)
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 148, maximum: 148 * 1.35), spacing: 20, alignment: .top)], alignment: .leading, spacing: 24) {
                ForEach(section.collections) { collection in
                    NavigationLink {
                        MusicCollectionView(collection: collection, viewModel: viewModel)
                    } label: {
                        CollectionCard(collection: collection, width: nil)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button {
                            Task { await viewModel.toggleLike(collection: collection) }
                        } label: {
                            Label(
                                L.string(viewModel.isLikedSync(collection: collection) ? "favorites.unlike" : "favorites.like"),
                                systemImage: viewModel.isLikedSync(collection: collection) ? "heart.slash" : "heart")
                        }
                    }
                }
            }
            // Yingxia `pageContainer` (`GlassKit.swift:735-740`):
            // 16pt on all sides, content capped at 1240pt wide
            // (was 16 horizontal only, uncapped).
            .padding(16)
            .frame(maxWidth: 1240)
        }
        // The theme canvas (1.0.37, Yingxia `screenBackdrop`):
        // this grid page never had one, so it showed no theme
        // on device (Jack 2026-12-08 15:17 HST). The frame is
        // Yingxia's `screenBackdrop` itself, which sizes the
        // canvas to the whole page.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ThemeBackdrop(settings: viewModel.settingsStore.settings) }
        .navigationTitle(shelfTitle(section.id))
        .navigationBarTitleDisplayMode(.inline)
        // (1.0.54) Yingxia `musicPlayerInset`: this page carries its own strip inset.
        .alohaPlayerInset(player: viewModel.player)
    }

    private func shelfTitle(_ id: String) -> String {
        switch id {
        case MusicBrowse.charts: return L.string("browse.shelf.charts")
        case MusicBrowse.playlists: return L.string("browse.shelf.playlists")
        case MusicBrowse.albums: return L.string("browse.shelf.albums")
        default: return L.string("browse.shelf.moreCharts")
        }
    }
}

/// One collection card (spec §1): square cover + title
/// (.subheadline.medium, one line) + subtitle (.caption grey,
/// one line, `subtitle ?? platform name`). Shared by Browse,
/// Favorites and the artist page. Yingxia
/// `MusicCollectionTile` (`MusicMacBrowse.swift:98`): VStack
/// spacing 7, captions spacing 2, no caption padding, shadow
/// black 0.12 r6 y3 on the artwork. The cover's corner radius
/// is Yingxia `MusicArtwork`'s (`App/MusicMiniPlayer.swift:38`):
/// `size.map { max(4, $0 * 0.12) } ?? 12` — 17.76pt on a 148pt
/// shelf card, 12pt in the grid, where no size is passed. A nil
/// width fills the available width (Yingxia's adaptive grid
/// passes no size — `MusicArtwork` with no size grows square in
/// place).
struct CollectionCard: View {
    let collection: MusicCollection
    let width: CGFloat?

    /// Yingxia `MusicArtwork`'s radius rule (see above).
    private var artworkRadius: CGFloat { width.map { max(4, $0 * 0.12) } ?? 12 }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let cover = collection.artworkURL {
                // (1.0.87) The cover goes through the shared cache
                // (Yingxia `PosterImage`, `App/GlassKit.swift:2862`),
                // not a bare `AsyncImage`: a rebuilt row draws the
                // cached cover at once instead of re-downloading it
                // while the card shows the grey block.
                CachedCoverImage(url: cover) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.secondary.opacity(0.2)
                }
                .aspectRatio(1, contentMode: .fit)
                .frame(width: width, height: width)
                .frame(maxWidth: width == nil ? .infinity : nil)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: artworkRadius, style: .continuous))
                // The cover lifts off the canvas (Yingxia
                // `MusicCollectionTile`, App/MusicMacBrowse.swift:
                // `.shadow(color: .black.opacity(0.12), radius: 6,
                // y: 3)` on the artwork).
                .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
            } else {
                ZStack {
                    Color.secondary.opacity(0.2)
                    Image(systemName: collection.kind == .album ? "square.stack" : "music.note.list")
                        .font(.title)
                        .foregroundStyle(.secondary)
                }
                .aspectRatio(1, contentMode: .fit)
                .frame(width: width, height: width)
                .frame(maxWidth: width == nil ? .infinity : nil)
                .clipShape(RoundedRectangle(cornerRadius: artworkRadius, style: .continuous))
                .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(collection.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Text(collection.subtitle ?? L.platformName(collection.platform))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(width: width, alignment: .top)
        .frame(maxWidth: width == nil ? .infinity : nil, alignment: .top)
    }
}
