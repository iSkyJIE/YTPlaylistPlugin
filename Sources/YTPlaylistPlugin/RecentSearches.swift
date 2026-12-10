import Foundation

// MARK: - Recent searches (1.0.9 home / search)
//
// The last searches, newest first, shared by the home page's
// chips and the search page. Stored in UserDefaults under
// `aloha.recentSearches`, capped at 20 entries; a repeat moves
// to the front instead of duplicating. Plain strings only —
// nothing here is a credential or a playback secret.

@MainActor
final class RecentSearches: ObservableObject {
    static let defaultsKey = "aloha.recentSearches"
    static let maxEntries = 20

    @Published private(set) var queries: [String] = []

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        queries = Self.load(from: defaults)
    }

    /// Record a search: trimmed, non-empty, de-duplicated, newest
    /// first, capped at `maxEntries`.
    func add(_ query: String) {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        queries.removeAll { $0 == text }
        queries.insert(text, at: 0)
        queries = Array(queries.prefix(Self.maxEntries))
        persist()
    }

    func clear() {
        queries = []
        persist()
    }

    /// Forget one past search (Yingxia `SearchHistory.removing`,
    /// `Sources/TVCore/SearchHistory.swift:21-23`, via the `remove:`
    /// closure `MusicView` passes to its `RecentSearches`
    /// (`App/MusicView.swift:65-66`, HEAD 1e1ac37) — the chip's
    /// long-press Delete (`App/GlassKit.swift:1228-1237`)).
    func remove(_ query: String) {
        queries.removeAll { $0 == query }
        persist()
    }

    private static func load(from defaults: UserDefaults) -> [String] {
        guard let stored = defaults.object(forKey: defaultsKey) as? [String] else { return [] }
        return Array(stored.filter { !$0.isEmpty }.prefix(maxEntries))
    }

    private func persist() {
        defaults.set(queries, forKey: Self.defaultsKey)
    }
}
