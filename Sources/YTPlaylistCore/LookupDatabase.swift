import Foundation

// MARK: - Lookups database (1.0.106)
//
// Yingxia `LookupDatabase` (`Sources/TVCore/LookupDatabase.swift`,
// HEAD 1e1ac37) holds every looked-up answer in one Caches SQLite
// file. Aloha ports only the table the sound engine needs —
// songs' measured loudness (`MusicLoudnessStore`,
// `MusicLevelling.swift:130-165` there; the table is Yingxia's
// migration 3, `LookupDatabase.swift:44-48`). The other tables
// (TMDB matches, Douban scores, comic posters, source health)
// belong to features this plugin does not have, so they are not
// created here; the file name and the cap rule are Yingxia's.
enum LookupDatabase {
    /// The plugin's file; nil only when neither Caches nor the
    /// temporary folder can hold it (then nothing is kept).
    static let shared: Database? = open(url: Database.url(name: "Lookups", location: .caches))
        ?? open(url: FileManager.default.temporaryDirectory.appendingPathComponent("Lookups-\(UUID().uuidString).sqlite"))

    static func open(url: URL) -> Database? {
        guard let database = try? Database(url: url, disposable: true, migrations: migrations) else { return nil }
        // Rows are read one at a time: a small page cache is enough.
        _ = try? database.read { try $0.execute("PRAGMA cache_size = -512") }
        return database
    }

    static let migrations = [Database.Migration(1, sql: """
        CREATE TABLE music_loudness(key TEXT PRIMARY KEY, lufs REAL NOT NULL, peak REAL NOT NULL, seconds REAL NOT NULL,
                                    saved REAL NOT NULL) WITHOUT ROWID;
        CREATE INDEX music_loudness_saved ON music_loudness(saved);
        """)]

    /// Keeps the newest `limit` rows of `table` by `column` (indexed), deleting the rest.
    static func cap(_ table: String, by column: String, to limit: Int, _ db: Database.Connection) throws {
        try db.execute("DELETE FROM \(table) WHERE key IN (SELECT key FROM \(table) ORDER BY \(column) DESC LIMIT -1 OFFSET ?)", [.init(limit)])
    }
}
