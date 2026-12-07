import Foundation

// MARK: - Browse shelves (Yingxia `MusicBrowse.swift`)
//
// One shelf on the Browse page with nothing searched: charts,
// recommended playlists, new albums. Shelves with the same `id` from
// different catalogs show as one row, their items taking turns, so
// no catalog fills the start of the row. Adapted from Yingxia's
// `MusicBrowse` (model + merge only — the session model with its
// 6-hour cache lives in the plugin's Browse view model, where the
// @MainActor UI state belongs).

/// One shelf on the Browse page.
public struct MusicBrowseSection: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var collections: [MusicCollection]

    public init(id: String, title: String, collections: [MusicCollection]) {
        self.id = id
        self.title = title
        self.collections = collections
    }
}

/// Where the shelves come from: a catalog's charts, recommended
/// playlists and new albums. Opening one fetches its tracks from
/// the same catalog's `MusicCollectionSource`.
public protocol MusicBrowseSource: Sendable {
    var platform: MusicPlatform { get }
    /// The catalog's shelves, best first. Throws only when it has
    /// none to show.
    func browseSections() async throws -> [MusicBrowseSection]
}

public enum MusicBrowse {
    /// Shelf IDs the built-in catalogs share, so their charts land
    /// in one row, their playlists in another.
    public static let charts = "charts"
    public static let playlists = "playlists"
    public static let albums = "albums"
    public static let moreCharts = "moreCharts"
    /// Items a catalog puts on one shelf.
    static let shelfSize = 30

    /// One row per shelf ID, in the order the sources first list
    /// them. A shelf several sources share takes one item from each
    /// in turn, so no catalog fills the start of the row; repeats
    /// are dropped.
    public static func merge(_ answers: [[MusicBrowseSection]]) -> [MusicBrowseSection] {
        var order: [String] = []
        var parts: [String: [MusicBrowseSection]] = [:]
        for answer in answers {
            for section in answer where !section.collections.isEmpty {
                if parts[section.id] == nil { order.append(section.id) }
                parts[section.id, default: []].append(section)
            }
        }
        return order.compactMap { id in
            guard let shelves = parts[id], let first = shelves.first else { return nil }
            var seen = Set<String>()
            var items: [MusicCollection] = []
            for index in 0..<(shelves.map(\.collections.count).max() ?? 0) {
                for shelf in shelves where index < shelf.collections.count {
                    let item = shelf.collections[index]
                    if seen.insert(item.id).inserted { items.append(item) }
                }
            }
            return MusicBrowseSection(id: id, title: first.title, collections: items)
        }
    }
}
