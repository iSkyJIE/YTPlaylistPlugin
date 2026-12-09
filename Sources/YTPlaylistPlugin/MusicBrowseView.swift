import SwiftUI

// MARK: - Browse shelves (Yingxia UI spec §1, 1.0.9)
//
// Charts, recommended playlists and new albums from the QQ and
// NetEase catalogs, merged into shared rows (Yingxia's
// MusicBrowse.merge: shelves with the same id from different
// catalogs show as one row, items taking turns). A catalog that
// fails only drops its shelves — the page never fails as a whole.
// Shelves are cached for the session (6 hours, Yingxia's lifetime);
// the reload button fetches everything again. Tapping a card opens
// the collection page; the card style matches the home shelf.
//
// `MusicBrowseShelves` is the embeddable piece: the home page
// renders it inline, and `MusicBrowseView` (the full page) wraps
// it. Each instance loads once, on first display.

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
            MusicBrowseShelves(viewModel: viewModel)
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
struct MusicBrowseShelves: View {
    @ObservedObject var viewModel: AlohaViewModel
    @State private var sections: [MusicBrowseSection] = []
    @State private var failedPlatforms: [MusicPlatform] = []
    @State private var isLoading = false
    @State private var loadedAt: Date?
    @State private var gridSection: MusicBrowseSection?
    static let lifetime: TimeInterval = 6 * 60 * 60

    /// Sections in display order: charts → recommended playlists →
    /// new albums → anything else the catalogs sent.
    private var orderedSections: [MusicBrowseSection] {
        sections.sorted { browseGroupIndex($0.id) < browseGroupIndex($1.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            if !failedPlatforms.isEmpty, !sections.isEmpty {
                HStack(spacing: 8) {
                    Text(L.string("browse.partialFailed"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button(L.string("browse.retry")) {
                        Task { await load(refresh: true) }
                    }
                    .font(.footnote)
                }
            }
            if isLoading, sections.isEmpty {
                ProgressView(L.string("browse.loading"))
                    .frame(maxWidth: .infinity, alignment: .center)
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
                        // Yingxia uses `LazyHStack` here
                        // (`MusicMacBrowse.swift`): up to 60 covers
                        // must not all load at once (was eager HStack).
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(section.collections) { collection in
                                NavigationLink {
                                    MusicCollectionView(collection: collection, viewModel: viewModel)
                                } label: {
                                    CollectionCard(collection: collection, width: 148)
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
                    }
                }
            }
            if sections.isEmpty, !isLoading {
                if !failedPlatforms.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L.string("browse.partialFailed"))
                            .foregroundStyle(.secondary)
                        Button(L.string("browse.retry")) {
                            Task { await load(refresh: true) }
                        }
                        .buttonStyle(.bordered)
                    }
                } else {
                    Text(L.string("browse.empty"))
                        .foregroundStyle(.secondary)
                }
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
        // First display loads the shelves; later displays reuse
        // the session cache (see `load`).
        .task {
            await load(refresh: false)
        }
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

    /// Load the shelves (or reload them when `refresh`): each
    /// catalog answers in parallel; a failure only drops that
    /// catalog's shelves. A fresh load inside the lifetime is a
    /// no-op — the page keeps what it already showed.
    private func load(refresh: Bool) async {
        let stale = refresh || loadedAt.map { Date().timeIntervalSince($0) > Self.lifetime } ?? true
        guard stale || sections.isEmpty else { return }
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        let sources: [any MusicBrowseSource] = [QQMusicCatalog(), NeteaseMusicCatalog()]
        let answers = await withTaskGroup(of: (MusicPlatform, [MusicBrowseSection]?).self) { group in
            for source in sources {
                group.addTask { (source.platform, try? await source.browseSections()) }
            }
            var collected: [(MusicPlatform, [MusicBrowseSection]?)] = []
            for await item in group { collected.append(item) }
            return collected
        }
        var lists: [[MusicBrowseSection]] = []
        var failed: [MusicPlatform] = []
        for (platform, sections) in answers {
            if let sections { lists.append(sections) } else { failed.append(platform) }
        }
        sections = MusicBrowse.merge(lists)
        failedPlatforms = failed
        loadedAt = Date()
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
                AsyncImage(url: cover) { image in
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
