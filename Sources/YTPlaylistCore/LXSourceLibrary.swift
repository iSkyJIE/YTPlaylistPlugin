import Foundation

// MARK: - LX source library (Yingxia `LXSourceLibrary`)
//
// Persists imported LX source scripts in the module's data
// directory (the directory the host hands the module), the same
// pattern as `PlaylistStore`:
//
// - `lx-sources.json`: the metadata list (`LXSource`, in ask order)
// - `LXSources/<id>.js`: one script per source, atomically written
//
// What is stored: the script the user explicitly imported, its
// header info, the platforms it declared, and its origin URL for
// updates. What is NEVER stored: audio URLs — a script's answers
// are resolved fresh at play time and held only in memory, like
// every other audio address in this plugin.
//
// Scripts are third-party code and only ever run after the user
// explicitly imports them (see `JSCSourceRuntime`). The library
// itself never executes a script: it only stores text.

public actor LXSourceLibrary {
    /// Immutable after init, so it is safe to read without
    /// hopping onto the actor.
    public nonisolated let directory: URL
    /// Scripts larger than this are refused at import (Yingxia's
    /// 9 MB limit).
    public static let maxScriptBytes = 9_000_000

    private var metadataURL: URL { directory.appendingPathComponent("lx-sources.json") }
    private var scriptsDirectory: URL { directory.appendingPathComponent("LXSources") }
    private func scriptURL(_ id: String) -> URL {
        scriptsDirectory.appendingPathComponent(id + ".js")
    }

    public init(directory: URL) {
        self.directory = directory
    }

    // MARK: Read

    /// All imported sources, in ask order (move-to-top reorders).
    /// A corrupt metadata file reads as an empty library — it
    /// never crashes the plugin, and the scripts on disk stay put.
    public func loadAll() -> [LXSource] {
        guard let data = try? Data(contentsOf: metadataURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let sources = try? decoder.decode([LXSource].self, from: data) else {
            return []
        }
        return sources
    }

    /// The stored script text for a source, or nil when it is not
    /// on disk (e.g. the user deleted the file outside the app).
    public func scriptText(_ id: String) -> String? {
        guard let data = try? Data(contentsOf: scriptURL(id)) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: Write

    /// Import a script: parse its header, store the script and a
    /// metadata record. `sources` are the platforms/qualities the
    /// script declared when loaded (empty before the first load —
    /// the caller fills them in after `JSCSourceRuntime.load`).
    /// Throws `.invalidResponse` for an empty or oversized script.
    @discardableResult
    public func add(
        script: String,
        sources: [String: [String]] = [:],
        origin: String? = nil
    ) throws -> LXSource {
        let data = Data(script.utf8)
        guard !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SourceError.invalidResponse("LX source: empty script")
        }
        guard data.count <= Self.maxScriptBytes else {
            throw SourceError.invalidResponse("LX source: script too large")
        }
        let source = LXSource(
            id: UUID().uuidString,
            info: LXSourceInfo.parseHeader(script: script),
            sources: sources,
            origin: origin,
            checksum: lxChecksum(data)
        )
        try writeScript(source.id, data: data)
        var all = loadAll()
        all.append(source)
        try save(all)
        return source
    }

    /// Replace a source's script (an update from its origin, or a
    /// re-paste) and refresh its header info and declared sources.
    /// The checksum decides whether the script actually changed.
    /// Returns the updated record, or nil when the id is unknown.
    @discardableResult
    public func update(
        id: String,
        script: String,
        sources: [String: [String]]
    ) throws -> LXSource? {
        let data = Data(script.utf8)
        guard !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              data.count <= Self.maxScriptBytes else {
            throw SourceError.invalidResponse("LX source: script too large")
        }
        var all = loadAll()
        guard let index = all.firstIndex(where: { $0.id == id }) else { return nil }
        all[index].info = LXSourceInfo.parseHeader(script: script)
        all[index].sources = sources
        all[index].checksum = lxChecksum(data)
        // A script replacement is an update: remember when it
        // happened (and that it was checked now) for the settings
        // detail line.
        all[index].updatedAt = Date()
        all[index].lastCheckedAt = Date()
        try writeScript(id, data: data)
        try save(all)
        return all[index]
    }

    /// Record that a source was checked for updates now, without
    /// changing its script (no update found, or the check failed).
    /// Used by the update flows so the settings page can show
    /// when each source was last checked.
    @discardableResult
    public func recordUpdateCheck(id: String) throws -> LXSource? {
        var all = loadAll()
        guard let index = all.firstIndex(where: { $0.id == id }) else { return nil }
        all[index].lastCheckedAt = Date()
        try save(all)
        return all[index]
    }

    /// Record the platforms/qualities a source declared when it
    /// was loaded, without touching its script.
    @discardableResult
    public func updateSources(id: String, sources: [String: [String]]) throws -> LXSource? {
        var all = loadAll()
        guard let index = all.firstIndex(where: { $0.id == id }) else { return nil }
        all[index].sources = sources
        try save(all)
        return all[index]
    }

    /// Enable or disable a source. Disabled sources are never
    /// asked for audio (the resolver only sees enabled ones).
    @discardableResult
    public func setEnabled(id: String, enabled: Bool) throws -> [LXSource] {
        var all = loadAll()
        guard let index = all.firstIndex(where: { $0.id == id }) else { return all }
        all[index].enabled = enabled
        try save(all)
        return all
    }

    /// Move a source to the front of the ask order: from the next
    /// track on, it is asked before the others.
    @discardableResult
    public func moveToTop(id: String) throws -> [LXSource] {
        var all = loadAll()
        guard let index = all.firstIndex(where: { $0.id == id }), index != 0 else { return all }
        let source = all.remove(at: index)
        all.insert(source, at: 0)
        try save(all)
        return all
    }

    /// Delete a source and its script file. Returns the new list.
    @discardableResult
    public func remove(id: String) throws -> [LXSource] {
        var all = loadAll()
        all.removeAll { $0.id == id }
        try save(all)
        try? FileManager.default.removeItem(at: scriptURL(id))
        return all
    }

    // MARK: Private

    private func writeScript(_ id: String, data: Data) throws {
        try FileManager.default.createDirectory(at: scriptsDirectory, withIntermediateDirectories: true)
        try data.write(to: scriptURL(id), options: .atomic)
    }

    private func save(_ sources: [LXSource]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(sources)
        try data.write(to: metadataURL, options: .atomic)
    }
}
