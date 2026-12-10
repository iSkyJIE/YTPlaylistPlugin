import Foundation
import Observation

// MARK: - Browse shelves (Yingxia `MusicBrowse.swift`)
//
// One shelf on the Browse page with nothing searched: charts,
// recommended playlists, new albums. Shelves with the same `id` from
// different catalogs show as one row, their items taking turns, so
// no catalog fills the start of the row. Adapted from Yingxia's
// `MusicBrowse` (model + merge). The session model below is
// Yingxia's `MusicBrowseModel` (`Sources/TVCore/MusicBrowse.swift:72`),
// owned by the module-shared view model (Yingxia's Store owns it,
// `App/Store.swift:17`) so the shelves survive a tab switch, a
// scroll-away or a search-and-clear instead of re-fetching every
// time the view is rebuilt (1.0.74).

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
    /// No shelves is an answer, not a failure: music extensions when none is imported.
    var mayBeEmpty: Bool { get }
}

extension MusicBrowseSource {
    public var mayBeEmpty: Bool { false }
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

/// The shelves, fetched when the Music page first shows with nothing searched and kept for the session.
/// A catalog that failed is asked again the next time the page shows, once its five-minute backoff
/// (1.0.87, Aloha adaptation) has passed; all of them after a few hours, since charts change daily.
/// Each catalog's shelves show as soon as it answers.
///
/// Yingxia `MusicBrowseModel` (`Sources/TVCore/MusicBrowse.swift:72-125`), ported: per-catalog
/// `answers` survive a view rebuild, `load()` only fetches what is `wanted` (missing or stale),
/// and shelves already shown stay until their catalog answers anew. `failedPlatforms` is an
/// Aloha addition — Yingxia only tracks `incomplete`, but Aloha's partial-failure banner and
/// empty state key off which catalogs failed, so the model records them.
@MainActor @Observable public final class MusicBrowseModel {
    public private(set) var sections: [MusicBrowseSection] = []
    public private(set) var loading = false
    /// A catalog failed last time; its shelves are missing.
    public private(set) var incomplete = false
    /// Which catalogs failed last time (Aloha addition, see above).
    public private(set) var failedPlatforms: [MusicPlatform] = []
    private let sources: [any MusicBrowseSource]
    private var answers: [Int: [MusicBrowseSection]] = [:]
    private var loadedAt: Date?
    /// When each catalog last failed, for the retry backoff
    /// (1.0.87, Aloha adaptation — see `load`): a failed catalog
    /// is not re-asked for five minutes, so a dead catalog is not
    /// re-fetched on every page appearance.
    private var failedAt: [Int: Date] = [:]
    static let lifetime: TimeInterval = 6 * 60 * 60
    /// How long a failed catalog is left alone before it is asked
    /// again (1.0.87, Aloha adaptation — Yingxia re-asks a failed
    /// catalog on the next page entry, with no backoff at all
    /// (`Sources/TVCore/MusicBrowse.swift:130-133`); the backoff
    /// is this plugin's own answer to a catalog that answers
    /// every failure with another failure, e.g. QQ's
    /// anonymous-caller refusal, code 2001).
    static let failureBackoff: TimeInterval = 5 * 60

    public init(sources: [any MusicBrowseSource]? = nil) {
        self.sources = sources ?? Self.defaultSources()
    }

    public nonisolated static func defaultSources() -> [any MusicBrowseSource] {
        [QQMusicCatalog(), NeteaseMusicCatalog()]
    }

    /// Fetches what is missing or stale; `refresh` fetches everything again. Shelves already shown stay
    /// until their catalog answers anew.
    ///
    /// (1.0.87) A catalog that failed is not re-asked for five minutes (`failureBackoff`): before this,
    /// every `load()` re-asked it, so a dead catalog was re-fetched on every page appearance — tab switch,
    /// scroll-away, search-and-clear — each one three QQ calls and three NetEase calls that all fail again.
    /// An explicit retry (`bypassBackoff`) asks at once. This backoff is an Aloha adaptation, not Yingxia:
    /// Yingxia re-asks a failed catalog on the next page entry with no backoff
    /// (`Sources/TVCore/MusicBrowse.swift:130-133`).
    public func load(refresh: Bool = false, bypassBackoff: Bool = false, now: Date = Date()) async {
        guard !loading else { return }
        let stale = refresh || loadedAt.map { now.timeIntervalSince($0) > Self.lifetime } == true
        let wanted = sources.indices.filter { stale || answers[$0] == nil }
            .filter { bypassBackoff || !isBackedOff($0, now: now) }
        guard !wanted.isEmpty else { return }
        loading = true
        defer { loading = false }
        var failed: [Int] = []
        await withTaskGroup(of: (Int, [MusicBrowseSection]?).self) { group in
            for index in wanted {
                let source = sources[index]
                group.addTask { (index, try? await source.browseSections()) }
            }
            for await (index, answer) in group {
                guard let answer, !answer.isEmpty || sources[index].mayBeEmpty else {
                    failed.append(index)
                    continue
                }
                answers[index] = answer
                failedAt[index] = nil
                sections = MusicBrowse.merge(sources.indices.compactMap { answers[$0] })
            }
        }
        // Leaving the page cancels the fetch; that is not a failure, and the next visit finishes it.
        // (A cancelled fetch also leaves no backoff behind: nothing was answered either way.)
        guard !Task.isCancelled else { return }
        for index in failed { failedAt[index] = now }
        // A catalog still inside its backoff has no shelves either:
        // it stays failed until it is asked again.
        let stillBackedOff = sources.indices.filter { answers[$0] == nil && isBackedOff($0, now: now) }
        failedPlatforms = Array(Set(failed).union(stillBackedOff)).sorted().map { sources[$0].platform }
        incomplete = !failedPlatforms.isEmpty
        // The clock runs from the last time every catalog was asked, not from a retry of one.
        if wanted.count == sources.count { loadedAt = now }
    }

    /// Whether `index` failed too recently to be asked again.
    private func isBackedOff(_ index: Int, now: Date) -> Bool {
        guard let at = failedAt[index] else { return false }
        return now.timeIntervalSince(at) < Self.failureBackoff
    }

    /// Fetches `platform`'s shelves again, the others staying: after music extensions were added or turned off.
    public func reload(_ platform: MusicPlatform) async {
        for index in sources.indices where sources[index].platform == platform { answers[index] = nil }
        sections = MusicBrowse.merge(sources.indices.compactMap { answers[$0] })
        // An explicit reload asks at once, backoff or not — the
        // same explicit-retry rule as the shelves' retry button.
        await load(bypassBackoff: true)
    }
}
