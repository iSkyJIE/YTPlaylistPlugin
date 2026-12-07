import SwiftUI

// MARK: - Browse (Yingxia's Music page shelves)
//
// Charts, recommended playlists and new albums from the QQ and
// NetEase catalogs, merged into shared rows (Yingxia's
// MusicBrowse.merge: shelves with the same id from different
// catalogs show as one row, items taking turns). A catalog that
// fails only drops its shelves — the page never fails as a whole.
// Shelves are cached for the session (6 hours, Yingxia's lifetime);
// the reload button fetches everything again. Tapping a card opens
// the collection page; the card style matches the home shelf.

struct MusicBrowseView: View {
    @ObservedObject var viewModel: YTPlaylistViewModel
    @State private var sections: [MusicBrowseSection] = []
    @State private var failedPlatforms: [MusicPlatform] = []
    @State private var isLoading = false
    @State private var loadedAt: Date?
    static let lifetime: TimeInterval = 6 * 60 * 60

    var body: some View {
        GeometryReader { geo in
            List {
                if !failedPlatforms.isEmpty {
                    Section {
                        ForEach(failedPlatforms, id: \.self) { platform in
                            Label(
                                String(format: L.string("browse.platformFailed"), L.platformName(platform)),
                                systemImage: "exclamationmark.triangle"
                            )
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        }
                    }
                }
                if isLoading, sections.isEmpty {
                    Section {
                        ProgressView(L.string("browse.loading"))
                    }
                }
                ForEach(sections) { section in
                    Section {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: 12) {
                                ForEach(section.collections) { collection in
                                    NavigationLink {
                                        MusicCollectionView(collection: collection, viewModel: viewModel)
                                    } label: {
                                        CollectionCard(collection: collection, width: cardWidth(containerWidth: geo.size.width))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 2)
                            .padding(.vertical, 2)
                        }
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                    } header: {
                        Text(shelfTitle(section.id))
                    }
                }
                if sections.isEmpty, !isLoading {
                    Section {
                        Text(L.string("browse.empty"))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(L.string("browse.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await load(refresh: true) }
                    } label: {
                        Label(L.string("home.refresh"), systemImage: "arrow.clockwise")
                    }
                }
            }
            .task {
                await load(refresh: false)
            }
        }
    }

    /// Card width mirrors the home shelf (~42% of the container,
    /// capped) so the rows fit every Duo morphology.
    private func cardWidth(containerWidth: CGFloat) -> CGFloat {
        min(containerWidth * 0.42, 220)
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

/// One collection card: square cover, title, subtitle — the same
/// card the home shelf uses, shared by Browse and Favorites.
struct CollectionCard: View {
    let collection: MusicCollection
    let width: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let cover = collection.artworkURL {
                AsyncImage(url: cover) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.secondary.opacity(0.2)
                }
                .frame(width: width, height: width)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 10))
            } else {
                Image(systemName: collection.kind == .album ? "opticaldisc" : "music.note.list")
                    .font(.title)
                    .foregroundStyle(.secondary)
                    .frame(width: width, height: width)
                    .background(Color.secondary.opacity(0.2))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(collection.title)
                    .font(.headline)
                    .lineLimit(2)
                if let subtitle = collection.subtitle {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    Text(L.string(collection.kind == .album ? "collection.album" : "collection.playlist"))
                    if let count = collection.trackCount {
                        Text(String(format: L.string("home.tracksCount"), count))
                    }
                    if let year = collection.year {
                        Text(year)
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 2)
        }
        .frame(width: width, alignment: .top)
    }
}
