import Foundation
import Combine

// MARK: - Extension library store (Yingxia `MusicExtensions` UI half)
//
// The ObservableObject the settings UI and the player share. It
// owns the core `ExtLibrary` (metadata + scripts on disk) and the
// `ExtRuntime` (loaded sessions), and translates between them:
//
// - Import (URL / pasted text / file data / bundled example):
//   download or take the text, store the script, load it in the
//   runtime to discover its declared platforms - a script that
//   cannot load (or registers nothing) is not saved. A failed
//   import never leaves a half-added extension.
// - Management: enable / disable / move-to-top / delete / update
//   from the origin URL. An update that downloads the same script
//   again (same text) is a no-op.
// - Playback: `providersAndRoutes()` builds one
//   `ExtStreamProvider` per enabled extension plus its routes, in
//   list order, to be appended after the subscription channels
//   and the LX sources in the resolver. `catalogs()` builds one
//   `ExtCatalog` per enabled extension for the search page.
//   Extensions that never loaded (empty declared platforms) are
//   skipped - they cannot resolve anything.
//
// Import errors are `ExtImportError` with a localization key; the
// UI shows the key, never the script's own text.

enum ExtImportError: Error {
    case invalidURL
    case downloadFailed
    case notText
    case tooLarge
    case loadFailed
    case noOrigin

    var localizationKey: String {
        switch self {
        case .invalidURL: return "ext.import.invalidURL"
        case .downloadFailed: return "ext.import.downloadFailed"
        case .notText: return "ext.import.notText"
        case .tooLarge: return "ext.import.tooLarge"
        case .loadFailed: return "ext.import.loadFailed"
        case .noOrigin: return "ext.import.noOrigin"
        }
    }
}

@MainActor
final class ExtLibraryStore: ObservableObject {
    /// Download timeout for an import from a URL.
    static let importTimeout: TimeInterval = 10

    @Published private(set) var extensions: [MusicExtension] = []

    private let library: ExtLibrary
    private let runtime = ExtRuntime()
    private let session = URLSession(configuration: .ephemeral)

    /// The LX Music bridge the runtime hands to every extension
    /// session (`ext.lx.request`). Set by the module once the LX
    /// source store exists; nil = extensions have no LX bridge.
    var lxBridge: ExtLXBridge? {
        get { runtime.lxBridge }
        set { runtime.lxBridge = newValue }
    }

    init(dataDirectory: URL) {
        self.library = ExtLibrary(directory: dataDirectory)
    }

    /// Test / preview entry point: an explicit directory.
    init(library: ExtLibrary) {
        self.library = library
    }

    // MARK: Refresh + session warm-up

    /// Reload the list from disk and warm the runtime sessions for
    /// every enabled extension. An extension that fails to load now
    /// is simply skipped for playback until the user updates it -
    /// the failure never blocks the other extensions.
    func refresh() async {
        extensions = await library.loadAll()
        var changed = false
        for ext in extensions where ext.enabled {
            guard let script = await library.scriptText(ext.id) else { continue }
            do {
                let platforms = try await runtime.load(ext: ext, script: script)
                if platforms != ext.platforms {
                    _ = try await library.update(ext, script: script, platforms: platforms)
                    changed = true
                }
            } catch {
                continue
            }
        }
        if changed {
            extensions = await library.loadAll()
        }
    }

    // MARK: Import

    /// Import from a URL the user pasted. Downloads the script
    /// (at most 9 MB), stores it, and loads it to discover its
    /// platforms. Returns the added extension.
    func importFromURL(_ urlString: String) async throws -> MusicExtension {
        let text = try await downloadScript(from: urlString)
        return try await importScript(text, origin: urlString.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Download a script from a URL as UTF-8 text (at most 9 MB).
    private func downloadScript(from urlString: String) async throws -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host != nil else {
            throw ExtImportError.invalidURL
        }
        var request = URLRequest(url: url, timeoutInterval: Self.importTimeout)
        request.setValue("AlohaMusic/1.0", forHTTPHeaderField: "User-Agent")
        let data: Data
        do {
            (data, _) = try await session.fetchData(for: request)
        } catch {
            throw ExtImportError.downloadFailed
        }
        guard data.count <= ExtLibrary.maxScriptBytes else {
            throw ExtImportError.tooLarge
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw ExtImportError.notText
        }
        return text
    }

    /// Import pasted script text (or file data decoded as text).
    /// `origin` is the URL for updates, or nil for pasted/file
    /// imports (those cannot be updated from the network).
    func importScript(_ text: String, origin: String? = nil) async throws -> MusicExtension {
        let added = try await library.add(script: text, origin: origin)
        do {
            let platforms = try await runtime.load(ext: added, script: text)
            guard !platforms.isEmpty else { throw ExtImportError.loadFailed }
            _ = try await library.update(added, script: text, platforms: platforms)
        } catch {
            // A script that cannot load is not saved: roll back.
            _ = try? await library.remove(added.id)
            runtime.drop(extID: added.id)
            throw ExtImportError.loadFailed
        }
        extensions = await library.loadAll()
        return added
    }

    /// Import a file the user picked (`.fileImporter` hands over
    /// the bytes). The file must be UTF-8 script text.
    func importFileData(_ data: Data, fileName: String?) async throws -> MusicExtension {
        guard data.count <= ExtLibrary.maxScriptBytes else {
            throw ExtImportError.tooLarge
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw ExtImportError.notText
        }
        return try await importScript(text)
    }

    /// Import the bundled iTunes preview example (no download).
    /// A no-op when it is already imported (matched by name).
    func importExample() async throws -> MusicExtension {
        if let existing = extensions.first(where: { $0.name == ExtHeader.parse(ExtExample.itunesPreview).name }) {
            return existing
        }
        return try await importScript(ExtExample.itunesPreview)
    }

    // MARK: Management

    func setEnabled(_ ext: MusicExtension, enabled: Bool) async {
        try? await library.setEnabled(ext.id, enabled: enabled)
        extensions = await library.loadAll()
        if !enabled {
            runtime.drop(extID: ext.id)
        } else if let script = await library.scriptText(ext.id) {
            _ = try? await runtime.load(ext: ext, script: script)
        }
    }

    func moveToTop(_ ext: MusicExtension) async {
        try? await library.moveToTop(ext.id)
        extensions = await library.loadAll()
    }

    func remove(_ ext: MusicExtension) async {
        runtime.drop(extID: ext.id)
        try? await library.remove(ext.id)
        extensions = await library.loadAll()
    }

    /// Re-download an extension from its origin URL and replace
    /// its script. Returns false when the script is unchanged
    /// (same text - no-op). Throws when the extension has no
    /// origin, the download fails, or the new script cannot load
    /// (the old script stays on disk in that case).
    @discardableResult
    func update(_ ext: MusicExtension) async throws -> Bool {
        guard let origin = ext.origin, !origin.isEmpty else {
            throw ExtImportError.noOrigin
        }
        let text = try await downloadScript(from: origin)
        let current = await library.scriptText(ext.id)
        if text == current {
            return false
        }
        // Drop the old session first: the runtime reuses a live
        // session by id, and the new script must be the one that
        // loads. If the new script fails to load, the old script
        // is still on disk and `refresh()` reloads it.
        runtime.drop(extID: ext.id)
        do {
            let platforms = try await runtime.load(ext: ext, script: text)
            guard !platforms.isEmpty else { throw ExtImportError.loadFailed }
            _ = try await library.update(ext, script: text, platforms: platforms)
        } catch {
            throw ExtImportError.loadFailed
        }
        extensions = await library.loadAll()
        return true
    }

    // MARK: Playback

    /// One provider + one route per enabled extension, in list
    /// order. Extensions that never loaded (empty declared
    /// platforms) are skipped - they cannot resolve anything.
    func providersAndRoutes() -> ([any MusicStreamProvider], [MusicRoutes.Route]) {
        var providers: [any MusicStreamProvider] = []
        var routes: [MusicRoutes.Route] = []
        for ext in extensions where ext.enabled && !ext.platforms.isEmpty {
            let provider = ExtStreamProvider(ext: ext, runtime: runtime)
            providers.append(provider)
            routes.append(MusicRoutes.Route(.ext, provider.id))
        }
        return (providers, routes)
    }

    /// One search catalog per enabled extension, in list order.
    func catalogs() -> [any MusicCatalogSource] {
        extensions
            .filter { $0.enabled && !$0.platforms.isEmpty }
            .map { ExtCatalog(ext: $0, runtime: runtime) }
    }
}
