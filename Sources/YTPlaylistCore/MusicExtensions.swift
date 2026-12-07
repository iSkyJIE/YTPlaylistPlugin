import Foundation

// MARK: - Music extensions (Yingxia `MusicExtensions`, adapted)
//
// An extension is a user-imported `.ext` JavaScript file that
// adds a capability to the player — in this plugin, a search
// catalog plus an audio resolver (see `ExtCatalog` /
// `ExtStreamProvider` in the plugin layer). The file format is
// Yingxia's: a leading comment block declares the extension
// (`// @name` / `// @version` / `// @description` / `// @author`),
// then the script calls `ext.register({...})` with `search` and
// `getUrl` functions and the platforms it covers.
//
// The library only stores files the user explicitly imports (URL /
// paste / file), one script per extension, in the module's data
// directory — the same pattern as `LXSourceLibrary`:
//   - `extensions.json`: the metadata list, in ask order
//   - `Extensions/<id>.ext`: one script per extension
//
// What is stored: the script the user imported, its header info,
// and its origin URL for updates. What is NEVER stored: audio
// URLs — an extension's answers are resolved fresh at play time
// and held only in memory, like every other audio address.
//
// Extensions are third-party code and only run after the user
// explicitly imports them (see `ExtRuntime`); the library itself
// never executes a script: it only stores text. A bundled example
// extension (iTunes preview search) ships as a Swift string in
// `ExtExample`, so it can be imported with one tap without any
// download — it uses only the public iTunes Search API.

/// One imported extension's metadata (the header + library state).
public struct MusicExtension: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var version: String
    public var description: String
    public var author: String
    /// The platforms the script declared at load time (empty
    /// before the first load — the caller fills them in after
    /// `ExtRuntime.load`).
    public var platforms: [MusicPlatform]
    public var enabled: Bool
    public var origin: String?
    public var addedDate: Date

    public init(
        id: String = UUID().uuidString,
        name: String,
        version: String = "",
        description: String = "",
        author: String = "",
        platforms: [MusicPlatform] = [],
        enabled: Bool = true,
        origin: String? = nil,
        addedDate: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.description = description
        self.author = author
        self.platforms = platforms
        self.enabled = enabled
        self.origin = origin
        self.addedDate = addedDate
    }
}

/// The parsed `// @...` header of an `.ext` script. Pure, covered
/// by tests. Missing fields fall back to defaults; a script with
/// no header at all still imports (its name is "Extension").
public struct ExtHeader: Sendable, Equatable {
    public var name: String
    public var version: String
    public var description: String
    public var author: String

    public init(name: String = "Extension", version: String = "", description: String = "", author: String = "") {
        self.name = name
        self.version = version
        self.description = description
        self.author = author
    }

    /// Parse the leading `// @key value` lines. Only lines before
    /// the first non-comment, non-empty line count; a `@key` line
    /// is at most 200 characters (a script's header is not a
    /// place for a payload).
    public static func parse(_ script: String) -> ExtHeader {
        var header = ExtHeader()
        for rawLine in script.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            guard line.hasPrefix("//") else { break }
            let body = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
            guard body.hasPrefix("@"), body.count <= 200 else { continue }
            let parts = body.dropFirst().split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 2 else { continue }
            let value = String(parts[1]).trimmingCharacters(in: .whitespaces)
            switch String(parts[0]).lowercased() {
            case "name": if !value.isEmpty { header.name = value }
            case "version": header.version = value
            case "description": header.description = value
            case "author": header.author = value
            default: break
            }
        }
        return header
    }
}

public actor ExtLibrary {
    /// Immutable after init, so it is safe to read without
    /// hopping onto the actor.
    public nonisolated let directory: URL
    /// Scripts larger than this are refused at import (the same
    /// 9 MB limit as LX sources).
    public static let maxScriptBytes = 9_000_000

    private var metadataURL: URL { directory.appendingPathComponent("extensions.json") }
    private var scriptsDirectory: URL { directory.appendingPathComponent("Extensions") }
    private func scriptURL(_ id: String) -> URL {
        scriptsDirectory.appendingPathComponent(id + ".ext")
    }

    public init(directory: URL) {
        self.directory = directory
    }

    // MARK: Read

    /// All imported extensions, in ask order.
    /// A corrupt metadata file reads as an empty library — it
    /// never crashes the plugin, and the scripts on disk stay put.
    public func loadAll() -> [MusicExtension] {
        guard let data = try? Data(contentsOf: metadataURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let extensions = try? decoder.decode([MusicExtension].self, from: data) else {
            return []
        }
        return extensions
    }

    /// The stored script text for an extension, or nil when it is
    /// not on disk.
    public func scriptText(_ id: String) -> String? {
        guard let data = try? Data(contentsOf: scriptURL(id)) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: Write

    /// Import a script: parse its header, store the script and a
    /// metadata record. Throws `.invalidResponse` for an empty or
    /// oversized script.
    @discardableResult
    public func add(
        script: String,
        platforms: [MusicPlatform] = [],
        origin: String? = nil
    ) throws -> MusicExtension {
        let data = Data(script.utf8)
        guard !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SourceError.invalidResponse("Extension: empty script")
        }
        guard data.count <= Self.maxScriptBytes else {
            throw SourceError.invalidResponse("Extension: script too large")
        }
        let header = ExtHeader.parse(script)
        let ext = MusicExtension(
            name: header.name, version: header.version,
            description: header.description, author: header.author,
            platforms: platforms, origin: origin)
        var all = loadAll()
        all.append(ext)
        try saveAll(all)
        try FileManager.default.createDirectory(at: scriptsDirectory, withIntermediateDirectories: true)
        try data.write(to: scriptURL(ext.id), options: .atomic)
        return ext
    }

    /// Replace an extension's script (update from origin) and its
    /// declared platforms. Metadata (name etc.) is re-parsed from
    /// the new script's header.
    public func update(_ ext: MusicExtension, script: String, platforms: [MusicPlatform]) throws -> MusicExtension {
        let data = Data(script.utf8)
        guard !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SourceError.invalidResponse("Extension: empty script")
        }
        guard data.count <= Self.maxScriptBytes else {
            throw SourceError.invalidResponse("Extension: script too large")
        }
        let header = ExtHeader.parse(script)
        var updated = ext
        updated.name = header.name
        updated.version = header.version
        updated.description = header.description
        updated.author = header.author
        updated.platforms = platforms
        var all = loadAll()
        guard let index = all.firstIndex(where: { $0.id == ext.id }) else {
            throw SourceError.noResource
        }
        all[index] = updated
        try saveAll(all)
        try data.write(to: scriptURL(ext.id), options: .atomic)
        return updated
    }

    /// Enable / disable an extension (disabled extensions are
    /// never loaded and never asked).
    public func setEnabled(_ id: String, enabled: Bool) throws {
        var all = loadAll()
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        all[index].enabled = enabled
        try saveAll(all)
    }

    /// Move an extension to the top of the ask order.
    public func moveToTop(_ id: String) throws {
        var all = loadAll()
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        let ext = all.remove(at: index)
        all.insert(ext, at: 0)
        try saveAll(all)
    }

    /// Delete an extension: metadata record and script file.
    public func remove(_ id: String) throws {
        var all = loadAll()
        all.removeAll { $0.id == id }
        try saveAll(all)
        try? FileManager.default.removeItem(at: scriptURL(id))
    }

    private func saveAll(_ extensions: [MusicExtension]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(extensions)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: metadataURL, options: .atomic)
    }
}
