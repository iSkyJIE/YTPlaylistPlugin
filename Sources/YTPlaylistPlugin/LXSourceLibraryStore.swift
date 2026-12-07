import Foundation
import Combine

// MARK: - LX source library store (Yingxia `LXSourceLibrary` UI half)
//
// The ObservableObject the settings UI and the player share. It
// owns the core `LXSourceLibrary` (metadata + scripts on disk) and
// the `JSCSourceRuntime` (loaded sessions), and translates between
// them:
//
// - Import (URL / pasted text / file data): download or take the
//   text, store the script, load it in the runtime to discover
//   its declared platforms — a script that cannot load is not
//   saved. A failed import never leaves a half-added source.
// - Management: enable / disable / move-to-top / delete / update
//   from the origin URL. An update that downloads the same script
//   again (same checksum) is a no-op.
// - Playback: `providersAndRoutes()` builds one `LXMusicProvider`
//   per enabled source plus its routes, in list order, to be
//   appended after the subscription channels in the resolver.
//   Sources that never loaded (empty declared platforms) are
//   skipped — they cannot resolve anything.
//
// Import errors are `LXImportError` with a localization key; the
// UI shows the key, never the script's own text.

enum LXImportError: Error {
    case invalidURL
    case downloadFailed
    case notText
    case tooLarge
    case loadFailed
    case noOrigin

    var localizationKey: String {
        switch self {
        case .invalidURL: return "lx.import.invalidURL"
        case .downloadFailed: return "lx.import.downloadFailed"
        case .notText: return "lx.import.notText"
        case .tooLarge: return "lx.import.tooLarge"
        case .loadFailed: return "lx.import.loadFailed"
        case .noOrigin: return "lx.import.noOrigin"
        }
    }
}

@MainActor
final class LXSourceLibraryStore: ObservableObject {
    /// Download timeout for an import from a URL.
    static let importTimeout: TimeInterval = 10

    @Published private(set) var sources: [LXSource] = []

    private let library: LXSourceLibrary
    private let runtime = JSCSourceRuntime()
    private let session = URLSession(configuration: .ephemeral)

    init(dataDirectory: URL) {
        self.library = LXSourceLibrary(directory: dataDirectory)
    }

    /// Test / preview entry point: an explicit directory.
    init(library: LXSourceLibrary) {
        self.library = library
    }

    // MARK: Refresh + session warm-up

    /// Reload the list from disk and warm the runtime sessions for
    /// every enabled source. A source that fails to load now (its
    /// script fetches remote config that is gone, or it throws at
    /// load) is simply skipped for playback until the user updates
    /// it — the failure never blocks the other sources.
    func refresh() async {
        sources = await library.loadAll()
        var changed = false
        for source in sources where source.enabled {
            guard let script = await library.scriptText(source.id) else { continue }
            do {
                let declared = try await runtime.load(source: source, script: script)
                let encoded = encodeDeclared(declared)
                if encoded != source.sources {
                    _ = try await library.updateSources(id: source.id, sources: encoded)
                    changed = true
                }
            } catch {
                continue
            }
        }
        if changed {
            sources = await library.loadAll()
        }
    }

    // MARK: Import

    /// Import from a URL the user pasted. Downloads the script
    /// (at most 9 MB), stores it, and loads it to discover its
    /// platforms. Returns the added source.
    func importFromURL(_ urlString: String) async throws -> LXSource {
        let text = try await downloadScript(from: urlString)
        return try await importScript(text, origin: urlString.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Download a script from a URL as UTF-8 text (at most 9 MB).
    private func downloadScript(from urlString: String) async throws -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host != nil else {
            throw LXImportError.invalidURL
        }
        var request = URLRequest(url: url, timeoutInterval: Self.importTimeout)
        request.setValue("AlohaMusic/1.0", forHTTPHeaderField: "User-Agent")
        let data: Data
        do {
            (data, _) = try await session.fetchData(for: request)
        } catch {
            throw LXImportError.downloadFailed
        }
        guard data.count <= LXSourceLibrary.maxScriptBytes else {
            throw LXImportError.tooLarge
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw LXImportError.notText
        }
        return text
    }

    /// Import pasted script text (or file data decoded as text).
    /// `origin` is the URL for updates, or nil for pasted/file
    /// imports (those cannot be updated from the network).
    func importScript(_ text: String, origin: String? = nil) async throws -> LXSource {
        let added = try await library.add(script: text, origin: origin)
        do {
            let declared = try await runtime.load(source: added, script: text)
            _ = try await library.updateSources(id: added.id, sources: encodeDeclared(declared))
        } catch {
            // A script that cannot load is not saved: roll back.
            _ = try? await library.remove(id: added.id)
            runtime.drop(sourceID: added.id)
            throw LXImportError.loadFailed
        }
        sources = await library.loadAll()
        return added
    }

    /// Import a file the user picked (`.fileImporter` hands over
    /// the bytes). The file must be UTF-8 script text. The file
    /// name is accepted for a future "import as" display and is
    /// not needed today.
    func importFileData(_ data: Data, fileName: String?) async throws -> LXSource {
        guard data.count <= LXSourceLibrary.maxScriptBytes else {
            throw LXImportError.tooLarge
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw LXImportError.notText
        }
        return try await importScript(text)
    }

    // MARK: Management

    func setEnabled(_ source: LXSource, enabled: Bool) async {
        sources = (try? await library.setEnabled(id: source.id, enabled: enabled)) ?? sources
        if !enabled {
            runtime.drop(sourceID: source.id)
        } else if let script = await library.scriptText(source.id) {
            _ = try? await runtime.load(source: source, script: script)
        }
    }

    func moveToTop(_ source: LXSource) async {
        sources = (try? await library.moveToTop(id: source.id)) ?? sources
    }

    func remove(_ source: LXSource) async {
        runtime.drop(sourceID: source.id)
        sources = (try? await library.remove(id: source.id)) ?? sources
    }

    /// Re-download a source from its origin URL and replace its
    /// script. Returns false when the script is unchanged (same
    /// checksum — no-op). Throws when the source has no origin,
    /// the download fails, or the new script cannot load (the old
    /// script stays on disk in that case).
    @discardableResult
    func update(_ source: LXSource) async throws -> Bool {
        guard let origin = source.origin, !origin.isEmpty else {
            throw LXImportError.noOrigin
        }
        let text = try await downloadScript(from: origin)
        if lxChecksum(Data(text.utf8)) == source.checksum {
            return false
        }
        // Drop the old session first: the runtime reuses a live
        // session by id, and the new script must be the one that
        // loads. If the new script fails to load, the old script
        // is still on disk and `refresh()` reloads it.
        runtime.drop(sourceID: source.id)
        do {
            let declared = try await runtime.load(source: source, script: text)
            _ = try await library.update(id: source.id, script: text, sources: encodeDeclared(declared))
        } catch {
            throw LXImportError.loadFailed
        }
        sources = await library.loadAll()
        return true
    }

    // MARK: Playback wiring

    /// One provider per enabled source, plus its routes, in list
    /// order (move-to-top reorders). The caller appends these after
    /// the subscription channels — LX sources are the fallback,
    /// asked only when the channels fail. Sources with no declared
    /// platforms are skipped: they cannot resolve anything.
    func providersAndRoutes() -> ([any MusicStreamProvider], [MusicRoutes.Route]) {
        var providers: [any MusicStreamProvider] = []
        var routes: [MusicRoutes.Route] = []
        for source in sources where source.enabled {
            let provider = LXMusicProvider(source: source, runtime: runtime)
            providers.append(provider)
            // Platform order follows the search merge (QQ first).
            for platform in [MusicPlatform.qq, .netease, .kuwo, .migu] {
                guard source.platforms.contains(platform) else { continue }
                routes.append(MusicRoutes.Route(platform, provider.id))
            }
        }
        return (providers, routes)
    }

    // MARK: Private

    private func encodeDeclared(_ declared: [LXSourceKey: [LXQuality]]) -> [String: [String]] {
        var out: [String: [String]] = [:]
        for (key, qualities) in declared {
            out[key.rawValue] = qualities.map(\.rawValue)
        }
        return out
    }
}
