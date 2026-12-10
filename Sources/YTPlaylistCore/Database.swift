import Foundation

#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite3)
import CSQLite3
#endif

// MARK: - SQLite database (Yingxia `Database`, `Database.swift`, 65b207d)
//
// One SQLite file the plugin keeps for one purpose: the system's
// sqlite3, one connection, every call on one serial queue. Open it
// once and keep it (`Database(name:location:migrations:)`), then run
// statements in `read` or `write`; `write` is one transaction,
// rolled back if its body throws.
//
// - Location: `.support` (Application Support, kept and never
//   purged) for the listener's own data; `.caches` for what can be
//   fetched or worked out again. A `.caches` file that can't be
//   opened or migrated is deleted and started afresh; a `.support`
//   one throws instead.
// - Migrations: numbered steps, applied in order once each,
//   recorded in `PRAGMA user_version`.
// - Size: `usedBytes` / `fileBytes`, and `shrink(to:deleting:)`
//   deletes (oldest first, as its body decides) until the data
//   fits, then returns the freed pages to the system.
//
// WAL journal, foreign keys on, `auto_vacuum = INCREMENTAL` for
// files it creates.
//
// Adaptations for Aloha (Wave 1):
// - Linux: this VM's Swift has the libsqlite3 runtime but no
//   `SQLite3` module, so the import above takes `CSQLite3` — a
//   system-library target in Package.swift whose module map points
//   at the libsqlite3-dev header (`/usr/include/sqlite3.h`). On
//   Apple platforms the SDK's `SQLite3` module is used instead,
//   so the Xcode/iOS build is unchanged. CI installs
//   libsqlite3-dev in the core-linux job (see
//   .github/workflows/build.yml).
// - The file lives under `AlohaMusic/Databases`, not Yingxia's
//   `com.tvbox.yingxia/Databases` (`Database.swift:263-273`).
// - Yingxia's `writeLater` logs failures through its
//   `Diagnostics`; Aloha's is `MusicDiagnostics` below, and
//   `writeLater` records its failures there (never silently
//   swallowed anywhere else).

public final class Database: @unchecked Sendable {

    public enum Location: Sendable { case support, caches }

    public struct Migration: Sendable {
        public let version: Int
        public let apply: @Sendable (Connection) throws -> Void

        public init(_ version: Int, _ apply: @escaping @Sendable (Connection) throws -> Void) { self.version = version; self.apply = apply }

        /// A migration that runs SQL (one or more statements).
        public init(_ version: Int, sql: String) { self.init(version) { try $0.execute(sql) } }
    }

    public struct Failure: Error, CustomStringConvertible {
        public let code: Int32
        public let message: String

        public var description: String { "SQLite \(code): \(message)" }
    }

    /// A value bound to a statement's `?` or read from a column.
    public enum Value: Sendable, Equatable, ExpressibleByIntegerLiteral, ExpressibleByStringLiteral, ExpressibleByFloatLiteral, ExpressibleByNilLiteral {
        case null, integer(Int64), real(Double), text(String), blob(Data)

        public init(integerLiteral value: Int) { self = .integer(Int64(value)) }
        public init(stringLiteral value: String) { self = .text(value) }
        public init(floatLiteral value: Double) { self = .real(value) }
        public init(nilLiteral: ()) { self = .null }

        public init(_ value: Int) { self = .integer(Int64(value)) }
        public init(_ value: String?) { self = value.map(Value.text) ?? .null }
        public init(_ value: Data) { self = .blob(value) }
        public init(_ value: Double) { self = .real(value) }
        public init(_ value: Bool) { self = .integer(value ? 1 : 0) }
    }

    /// The current row of a query, valid only inside the closure it is handed to.
    public struct Row {
        fileprivate let statement: OpaquePointer

        public var count: Int { Int(sqlite3_column_count(statement)) }

        public func isNull(_ column: Int) -> Bool { sqlite3_column_type(statement, Int32(column)) == SQLITE_NULL }

        public func int(_ column: Int) -> Int { Int(sqlite3_column_int64(statement, Int32(column))) }

        public func double(_ column: Int) -> Double { sqlite3_column_double(statement, Int32(column)) }

        public func string(_ column: Int) -> String? {
            guard let text = sqlite3_column_text(statement, Int32(column)) else { return nil }
            return String(cString: text)
        }

        public func data(_ column: Int) -> Data? {
            guard !isNull(column) else { return nil }
            let length = Int(sqlite3_column_bytes(statement, Int32(column)))
            guard length > 0, let bytes = sqlite3_column_blob(statement, Int32(column)) else { return Data() }
            return Data(bytes: bytes, count: length)
        }
    }

    /// The open connection, handed to `read`, `write` and migrations; never kept outside them.
    public final class Connection {
        fileprivate let handle: OpaquePointer

        /// Prepared statements by SQL text, reused: a statement is compiled once per connection.
        private var statements: [String: OpaquePointer] = [:]

        fileprivate init(handle: OpaquePointer) { self.handle = handle }

        deinit { for statement in statements.values { sqlite3_finalize(statement) } }

        fileprivate func failure(_ code: Int32) -> Failure { Failure(code: code, message: String(cString: sqlite3_errmsg(handle))) }

        /// Runs SQL without results; several statements separated by `;` when nothing is bound.
        public func execute(_ sql: String, _ bindings: [Value] = []) throws {
            if bindings.isEmpty, sql.contains(";") {
                let code = sqlite3_exec(handle, sql, nil, nil, nil)
                guard code == SQLITE_OK else { throw failure(code) }
                return
            }
            try run(sql, bindings) { _ in }
        }

        /// Runs a query and maps each row.
        public func query<T>(_ sql: String, _ bindings: [Value] = [], _ map: (Row) throws -> T) throws -> [T] {
            var rows: [T] = []
            try run(sql, bindings) { rows.append(try map($0)) }
            return rows
        }

        /// The first column of the first row, or nil when there is none.
        public func scalar(_ sql: String, _ bindings: [Value] = []) throws -> Int? {
            var value: Int?
            try run(sql, bindings) { row in if value == nil, !row.isNull(0) { value = row.int(0) } }
            return value
        }

        /// Rows changed by the last insert, update or delete.
        public var changes: Int { Int(sqlite3_changes(handle)) }

        public var lastInsertRowID: Int { Int(sqlite3_last_insert_rowid(handle)) }

        private func run(_ sql: String, _ bindings: [Value], _ row: (Row) throws -> Void) throws {
            let statement = try prepare(sql)
            defer { sqlite3_reset(statement); sqlite3_clear_bindings(statement) }
            for (index, value) in bindings.enumerated() {
                let position = Int32(index + 1)
                let code: Int32 = switch value {
                case .null: sqlite3_bind_null(statement, position)
                case .integer(let number): sqlite3_bind_int64(statement, position, number)
                case .real(let number): sqlite3_bind_double(statement, position, number)
                case .text(let text): sqlite3_bind_text(statement, position, text, -1, transient)
                case .blob(let data): data.withUnsafeBytes { sqlite3_bind_blob(statement, position, $0.baseAddress, Int32($0.count), transient) }
                }
                guard code == SQLITE_OK else { throw failure(code) }
            }
            while true {
                let code = sqlite3_step(statement)
                if code == SQLITE_DONE { return }
                guard code == SQLITE_ROW else { throw failure(code) }
                try row(Row(statement: statement))
            }
        }

        private func prepare(_ sql: String) throws -> OpaquePointer {
            if let statement = statements[sql] { return statement }
            var statement: OpaquePointer?
            let code = sqlite3_prepare_v3(handle, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &statement, nil)
            guard code == SQLITE_OK, let statement else { throw failure(code) }
            statements[sql] = statement
            return statement
        }
    }

    public let url: URL

    private let queue: DispatchQueue
    private let connection: Connection

    /// `<Application Support or Caches>/AlohaMusic/Databases/<name>.sqlite`.
    public static func url(name: String, location: Location) -> URL {
        let directory: FileManager.SearchPathDirectory = location == .support ? .applicationSupportDirectory : .cachesDirectory
        return FileManager.default.urls(for: directory, in: .userDomainMask)[0]
            .appendingPathComponent("AlohaMusic/Databases", isDirectory: true).appendingPathComponent(name + ".sqlite")
    }

    public convenience init(name: String, location: Location, migrations: [Migration]) throws {
        try self.init(url: Self.url(name: name, location: location), disposable: location == .caches, migrations: migrations)
    }

    /// `disposable`: a file that fails to open or migrate is deleted and created again.
    public init(url: URL, disposable: Bool, migrations: [Migration]) throws {
        self.url = url
        queue = DispatchQueue(label: "Database " + url.lastPathComponent, qos: .utility)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            connection = try Self.open(url, migrations: migrations)
        } catch where disposable {
            Self.remove(url)
            connection = try Self.open(url, migrations: migrations)
        }
    }

    deinit { sqlite3_close_v2(connection.handle) }

    private static func open(_ url: URL, migrations: [Migration]) throws -> Connection {
        var handle: OpaquePointer?
        let code = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX, nil)
        guard code == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open"
            sqlite3_close_v2(handle)
            throw Failure(code: code, message: message)
        }
        let connection = Connection(handle: handle)
        do {
            sqlite3_busy_timeout(handle, 2000)
            // Set before the first table: only a new file takes it.
            try connection.execute("PRAGMA auto_vacuum = INCREMENTAL")
            _ = try connection.query("PRAGMA journal_mode = WAL") { $0.string(0) }
            try connection.execute("PRAGMA foreign_keys = ON")
            try connection.execute("PRAGMA synchronous = NORMAL")
            let current = try connection.scalar("PRAGMA user_version") ?? 0
            for migration in migrations.sorted(by: { $0.version < $1.version }) where migration.version > current {
                try connection.execute("BEGIN IMMEDIATE")
                do {
                    try migration.apply(connection)
                    try connection.execute("PRAGMA user_version = \(migration.version)")
                    try connection.execute("COMMIT")
                } catch {
                    try? connection.execute("ROLLBACK")
                    throw error
                }
            }
        } catch {
            _ = withExtendedLifetime(connection) { sqlite3_close_v2(handle) }
            throw error
        }
        return connection
    }

    /// Deletes a database file with its WAL and shared-memory files. Only for a database nobody has open.
    public static func remove(_ url: URL) {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
    }

    /// Runs `body` on the database's queue, outside any transaction.
    public func read<T>(_ body: (Connection) throws -> T) throws -> T {
        try queue.sync { try body(connection) }
    }

    /// Runs `body` in one transaction on the database's queue: committed when it returns, rolled back if it throws.
    public func write<T>(_ body: (Connection) throws -> T) throws -> T {
        try queue.sync { try transaction(body) }
    }

    /// On `queue`.
    private func transaction<T>(_ body: (Connection) throws -> T) throws -> T {
        try connection.execute("BEGIN IMMEDIATE")
        do {
            let value = try body(connection)
            try connection.execute("COMMIT")
            return value
        } catch {
            try? connection.execute("ROLLBACK")
            throw error
        }
    }

    /// Queues a `write` to run after those already queued, off the caller's thread. A failure is logged and rolled
    /// back, and `failed` told (on the database's queue); later reads see it once it ran (they wait on the same queue).
    /// (Yingxia `Database.swift:232-240`, HEAD 1e1ac37 — the failure goes to `Diagnostics` there, `MusicDiagnostics`
    /// here.)
    public func writeLater(_ body: @escaping @Sendable (Connection) throws -> Void, failed: (@Sendable (Error) -> Void)? = nil) {
        queue.async { [self] in
            do { try transaction(body) } catch {
                MusicDiagnostics.shared.record(.error, "database", "\(url.lastPathComponent) write failed: \(error)")
                failed?(error)
            }
        }
    }

    /// Bytes the data takes: pages in use, without the free list.
    public var usedBytes: Int {
        (try? read { connection in
            let size = try connection.scalar("PRAGMA page_size") ?? 4096
            return ((try connection.scalar("PRAGMA page_count") ?? 0) - (try connection.scalar("PRAGMA freelist_count") ?? 0)) * size
        }) ?? 0
    }

    /// Bytes on disk: the file and its write-ahead log.
    public var fileBytes: Int {
        ["", "-wal"].reduce(0) { total, suffix in
            total + ((try? FileManager.default.attributesOfItem(atPath: url.path + suffix)[.size] as? Int) ?? 0)
        }
    }

    /// Deletes until the data fits in `limit` bytes: `deleting` removes one batch (the oldest, say) per call and
    /// returns false when it has nothing left to remove. Then hands the freed pages back to the system.
    public func shrink(to limit: Int, deleting: (Connection) throws -> Bool) throws {
        var removed = false
        while usedBytes > limit {
            guard try write(deleting) else { break }
            removed = true
        }
        if removed { reclaim() }
    }

    /// Returns free pages to the system and empties the write-ahead log.
    public func reclaim() {
        _ = try? read { connection in
            try connection.execute("PRAGMA incremental_vacuum")
            _ = try connection.query("PRAGMA wal_checkpoint(TRUNCATE)") { $0.int(0) }
        }
    }
}

// MARK: - Diagnostics (Yingxia `Diagnostics`, `Sources/TVCore/Diagnostics.swift`, HEAD 1e1ac37)
//
// The smallest faithful equivalent of Yingxia's log: the same
// `record(level, category, message)` call the core's silent
// failures go through (scrobble/star, the local index, a
// `writeLater` failure), the same bounded in-memory buffer with
// a JSON-lines file beside it, and the same redaction of URL
// credentials and query strings before either is kept. What it
// deliberately leaves out, as disproportionate for the three
// call sites it serves: rotation across numbered files, the
// overload-dropped accounting, the export, and the diagnostics
// viewer — the log file below is the retrievable record, and a
// viewer can read `snapshot()` or that file when one is wanted.

/// How bad a diagnostics entry is (Yingxia `LogLevel`, `Diagnostics.swift:4-6`).
public enum MusicDiagnosticLevel: String, CaseIterable, Codable, Sendable {
    case debug, info, warning, error
}

/// One diagnostics entry (Yingxia `LogEntry`, `Diagnostics.swift:8-14`).
public struct MusicDiagnosticEntry: Identifiable, Codable, Sendable {
    public let id: UUID
    public let date: Date
    public let level: MusicDiagnosticLevel
    public let category: String
    public let message: String
}

/// Producers only take a short lock to append bounded records; formatting and all disk work belong to the utility
/// queue. At most one drain is scheduled. (Yingxia `Diagnostics`, `Diagnostics.swift:22-24`.)
public final class MusicDiagnostics: @unchecked Sendable {
    public static let shared = MusicDiagnostics()

    /// The JSON-lines file the entries are appended to, for retrieval outside the app.
    public let fileURL: URL
    private let queue = DispatchQueue(label: "aloha.diagnostics", qos: .utility)
    private let lock = NSLock()
    private var pending: [MusicDiagnosticEntry] = []
    private var scheduled = false
    private var recent: [MusicDiagnosticEntry] = []
    private let capacity: Int
    private let encoder = JSONEncoder()

    public init(directory: URL? = nil, capacity: Int = 512) {
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AlohaMusic/Logs", isDirectory: true)
        self.fileURL = base.appendingPathComponent("runtime-0.jsonl")
        self.capacity = max(1, capacity)
    }

    public func record(_ level: MusicDiagnosticLevel = .info, _ category: String, _ message: String) {
        // Bound producer work even when a caller emits an enormous line.
        let entry = MusicDiagnosticEntry(id: UUID(), date: Date(), level: level,
                                         category: String(category.prefix(80)), message: String(message.prefix(2048)))
        lock.lock()
        if pending.count < capacity { pending.append(entry) }
        else if (level == .error || level == .warning),
                let index = pending.firstIndex(where: { $0.level == .debug || $0.level == .info }) {
            pending.remove(at: index); pending.append(entry)
        }
        let start = !scheduled
        scheduled = true
        lock.unlock()
        if start { queue.asyncAfter(deadline: .now() + .milliseconds(250)) { self.drain() } }
    }

    /// A failure the listener saw, as an error with the error's domain and code. A cancellation is not a failure.
    /// (Yingxia `Diagnostics.failure`, `Diagnostics.swift:71-76`.)
    public func failure(_ category: String, _ context: String, _ error: Error) {
        if error is CancellationError || (error as NSError).domain == NSURLErrorDomain && (error as NSError).code == NSURLErrorCancelled { return }
        record(.error, category, context + " " + Self.describe(error))
    }

    public static func describe(_ error: Error) -> String {
        let error = error as NSError
        var text = "error=\(error.domain) \(error.code): \(error.localizedDescription)"
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            text += " underlying=\(underlying.domain) \(underlying.code): \(underlying.localizedDescription)"
        }
        return text
    }

    /// The entries kept in memory, newest last.
    public func snapshot() -> [MusicDiagnosticEntry] {
        lock.withLock { recent }
    }

    private func drain() {
        lock.lock()
        var batch = pending; pending.removeAll(keepingCapacity: true); scheduled = false
        lock.unlock()
        guard !batch.isEmpty else { return }
        let safe = batch.map { MusicDiagnosticEntry(id: $0.id, date: $0.date, level: $0.level, category: Self.redact($0.category), message: Self.redact($0.message)) }
        lock.withLock {
            recent.append(contentsOf: safe)
            if recent.count > 1000 { recent.removeFirst(recent.count - 1000) }
        }
        queue.async { [safe] in
            do {
                try FileManager.default.createDirectory(at: self.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                var buffer = Data()
                for entry in safe {
                    var line = try self.encoder.encode(entry); line.append(10)
                    buffer.append(line)
                }
                if FileManager.default.fileExists(atPath: self.fileURL.path) {
                    let handle = try FileHandle(forWritingTo: self.fileURL)
                    try handle.seekToEnd(); try handle.write(contentsOf: buffer); try handle.close()
                } else {
                    try buffer.write(to: self.fileURL, options: .atomic)
                }
            } catch {
                // The log file is best-effort: the in-memory snapshot still holds the entries.
            }
        }
    }

    // Raw output is untrusted. Strip URL credentials/query and common authorization headers before either the
    // snapshot or disk sees the text. (Yingxia `Diagnostics.redact`, `Diagnostics.swift:197-208`.)
    private static let patterns: [(NSRegularExpression, String)] = [
        (#"(?i)(https?://)[^\s/@]+:[^\s/@]+@"#, "$1[redacted]@"),
        (#"(?i)(https?://[^\s?#]+)[?#][^\s]*"#, "$1?[redacted]"),
        (#"(?im)(?<!unexpected )\b(authorization|cookie|set-cookie|token|password|secret|api[_-]?key)\b[\"\s]*[:=][^\r\n]*"#, "$1=[redacted]")
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    static func redact(_ text: String) -> String {
        patterns.reduce(text) { result, rule in
            rule.0.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: rule.1)
        }
    }
}

/// SQLite copies bound text and blobs before `sqlite3_bind_*` returns.
private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
