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
//   from the script's @updateUrl (else the import origin). An
//   update that downloads the same version and bytes again is a
//   no-op; a startup check and an "Update All" entry cover every
//   source at once (see `checkForUpdates`).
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
    /// The script loaded but plays none of the catalogs Yingxia
    /// searches (QQ Music, NetEase Cloud Music, Kuwo, Migu)
    /// (Yingxia `MusicLXSources.swift:178-193`).
    case declaresNothing

    var localizationKey: String {
        switch self {
        case .invalidURL: return "lx.import.invalidURL"
        case .downloadFailed: return "lx.import.downloadFailed"
        case .notText: return "lx.import.notText"
        case .tooLarge: return "lx.import.tooLarge"
        case .loadFailed: return "lx.import.loadFailed"
        case .noOrigin: return "lx.import.noOrigin"
        case .declaresNothing: return "lx.import.declaresNothing"
        }
    }
}

/// One source's outcome in an update check.
private enum LXUpdateCheckOutcome: Sendable {
    case updated
    case upToDate
    case failed
}

/// The outcome of one update check over the sources that have an
/// update address (their script's @updateUrl, else their import
/// origin). Sources with no update address are not counted — they
/// cannot be updated, which is expected, not a failure.
struct LXUpdateCheckResult: Equatable, Sendable {
    var updated: Int = 0
    var upToDate: Int = 0
    var failed: Int = 0
    var checkedAt: Date = Date()
}

@MainActor
final class LXSourceLibraryStore: ObservableObject {
    /// Download timeout for an import from a URL.
    static let importTimeout: TimeInterval = 10

    @Published private(set) var sources: [LXSource] = []
    /// The outcome of the last update check (startup or "Update
    /// All"), so the settings page can keep failures visible.
    @Published private(set) var lastCheckResult: LXUpdateCheckResult?
    /// Source ids whose script failed to load at the last
    /// `refresh()` (their stored platforms stay listed, so the
    /// resolver still asks them — the settings row shows the
    /// failure instead of hiding it, 1.0.103 audit Area 7 G23).
    @Published private(set) var loadFailedIDs: Set<String> = []
    /// Health store the refresh records load failures in (set
    /// by the module; nil = no recording).
    var health: SourceHealthStore?

    /// The check already running, if any: a second caller awaits
    /// the same run instead of downloading everything twice.
    private var updateCheckTask: Task<LXUpdateCheckResult, Never>?
    /// Whether the once-per-launch startup check already ran.
    private var didRunStartupUpdateCheck = false

    private let library: LXSourceLibrary
    private let runtime = JSCSourceRuntime()
    private let session = URLSession(configuration: .ephemeral)

    init(dataDirectory: URL) {
        self.library = LXSourceLibrary(directory: dataDirectory)
        wireScriptLoader()
    }

    /// Test / preview entry point: an explicit directory.
    init(library: LXSourceLibrary) {
        self.library = library
        wireScriptLoader()
    }

    /// Give the runtime a way to fetch a script on demand
    /// (`musicUrl` reloads a missing session instead of failing):
    /// the live record and its script, or nil when the source is
    /// gone or disabled. Weak capture — the store owns the runtime.
    private func wireScriptLoader() {
        // `setScriptLoader` is nonisolated: the runtime is a plain
        // actor and this runs in `init`, which cannot await.
        runtime.setScriptLoader { [weak self] id in
            guard let self else { return nil }
            guard let source = self.sources.first(where: { $0.id == id }),
                  source.enabled,
                  let script = await self.library.scriptText(id) else { return nil }
            return (source, script)
        }
    }

    // MARK: Refresh + session warm-up

    /// Reload the list from disk and warm the runtime sessions for
    /// every enabled source. A source that fails to load now (its
    /// script fetches remote config that is gone, or it throws at
    /// load) is simply skipped for playback until the user updates
    /// it — the failure never blocks the other sources.
    ///
    /// Loads run in parallel: a sequential pass costs up to 20 s
    /// per source (the `inited` wait), so 16 sources could keep
    /// playback resolution waiting for minutes; in parallel the
    /// whole warm-up costs roughly the slowest single load.
    /// Declared-platform writes are applied afterwards, one by
    /// one, so the metadata file is never written concurrently.
    func refresh() async {
        sources = await library.loadAll()
        let updates = await withTaskGroup(of: (String, [String: [String]])?.self) { group in
            for source in sources where source.enabled {
                group.addTask {
                    guard let script = await self.library.scriptText(source.id) else { return nil }
                    do {
                        let declared = try await self.runtime.load(source: source, script: script)
                        return (source.id, self.encodeDeclared(declared))
                    } catch {
                        return nil
                    }
                }
            }
            var collected: [(String, [String: [String]])] = []
            for await item in group {
                if let item { collected.append(item) }
            }
            return collected
        }
        // A source that loaded once but fails now keeps its stored
        // platforms and routes — and is retried on every tap. The
        // failure is recorded against its health (per stored
        // platform, under the resolver's key) and kept visible in
        // settings, instead of silently staying broken (audit
        // Area 7 G23; Yingxia records the load failure the same
        // way its resolver records a resolve failure).
        let loadedIDs = Set(updates.map(\.0))
        var failedIDs: Set<String> = []
        for source in sources where source.enabled && !loadedIDs.contains(source.id) {
            failedIDs.insert(source.id)
            if let health {
                for platform in source.platforms {
                    try? await health.recordFailure(
                        "lx:\(source.id)|\(platform.rawValue)|resolve",
                        error: .invalidResponse("LX source failed to load"))
                }
            }
        }
        loadFailedIDs = failedIDs
        var changed = false
        for (id, encoded) in updates {
            guard let current = sources.first(where: { $0.id == id }),
                  encoded != current.sources else { continue }
            if (try? await library.updateSources(id: id, sources: encoded)) != nil {
                changed = true
            }
        }
        if changed {
            sources = await library.loadAll()
        }
    }

    /// Ask one LX source for an audio address (the extension LX
    /// bridge's ask, 1.0.103 audit Area 7 G24): the script's
    /// `musicUrl` for `key` at `quality`. The bridge picks the
    /// quality per source (`LXSourceKey.quality`, lossless
    /// fallback) and asks enabled sources in turn; this only
    /// forwards to the runtime.
    func lxMusicURL(source: LXSource, key: LXSourceKey, quality: LXQuality, musicInfo: [String: Any]) async throws -> String {
        try await runtime.musicUrl(source: source, key: key, quality: quality, musicInfo: musicInfo)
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
            // A script that plays none of the catalogs Yingxia
            // searches is not a source at all (Yingxia
            // `MusicLXSources.swift:178-193`): it is not saved.
            guard !declared.isEmpty else {
                _ = try? await library.remove(id: added.id)
                await runtime.drop(sourceID: added.id)
                throw LXImportError.declaresNothing
            }
            _ = try await library.updateSources(id: added.id, sources: encodeDeclared(declared))
        } catch let error as LXImportError {
            throw error
        } catch {
            // A script that cannot load is not saved: roll back.
            _ = try? await library.remove(id: added.id)
            await runtime.drop(sourceID: added.id)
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
            await runtime.drop(sourceID: source.id)
        } else if let script = await library.scriptText(source.id) {
            _ = try? await runtime.load(source: source, script: script)
        }
    }

    func moveToTop(_ source: LXSource) async {
        sources = (try? await library.moveToTop(id: source.id)) ?? sources
    }

    func remove(_ source: LXSource) async {
        await runtime.drop(sourceID: source.id)
        sources = (try? await library.remove(id: source.id)) ?? sources
    }

    /// Re-download a source from its update address — the
    /// script's own @updateUrl first, else the URL it was
    /// imported from — and replace its script when the download
    /// is newer. Returns false when nothing changed (same version
    /// and same checksum — no-op). Throws when the source has no
    /// update address, the download fails, or the new script
    /// cannot load (the old script stays on disk in that case).
    /// A newer @version counts as an update even when the bytes
    /// happen to match; the same version with different bytes
    /// counts too (the author fixed something without bumping the
    /// version).
    @discardableResult
    func update(_ source: LXSource) async throws -> Bool {
        let url = source.updateURL
        guard !url.isEmpty else {
            throw LXImportError.noOrigin
        }
        let text = try await downloadScript(from: url)
        let newInfo = LXSourceInfo.parseHeader(script: text)
        let newChecksum = lxChecksum(Data(text.utf8))
        guard LXSourceInfo.isUpdate(
            newVersion: newInfo.version, newChecksum: newChecksum,
            oldVersion: source.info.version, oldChecksum: source.checksum
        ) else {
            // Checked, nothing new: record the check so the
            // settings detail shows it.
            _ = try? await library.recordUpdateCheck(id: source.id)
            sources = await library.loadAll()
            return false
        }
        // Drop the old session first: the runtime reuses a live
        // session by id, and the new script must be the one that
        // loads. If the new script fails to load, the old script
        // is still on disk and `refresh()` reloads it.
        await runtime.drop(sourceID: source.id)
        do {
            let declared = try await runtime.load(source: source, script: text)
            _ = try await library.update(id: source.id, script: text, sources: encodeDeclared(declared))
        } catch {
            _ = try? await library.recordUpdateCheck(id: source.id)
            throw LXImportError.loadFailed
        }
        sources = await library.loadAll()
        return true
    }

    // MARK: Update checks

    /// Check every source that has an update address for a newer
    /// script, in parallel, and install the updates found. A
    /// second caller while a check is running awaits the same
    /// run. The outcome is kept in `lastCheckResult` so the
    /// settings page can show failures; it is also returned for
    /// the "Update All" status line.
    @discardableResult
    func checkForUpdates() async -> LXUpdateCheckResult {
        if let task = updateCheckTask {
            // (1.0.73) Same forwarding as JSCSourceRuntime.load:
            // awaiting a task's value ignores the waiter's cancel.
            return await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return LXUpdateCheckResult() }
            let result = await self.runUpdateCheck()
            self.lastCheckResult = result
            return result
        }
        updateCheckTask = task
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        updateCheckTask = nil
        return result
    }

    /// Manual "Update All" from the settings page: always runs a
    /// full check (the once-per-launch guard does not apply).
    @discardableResult
    func updateAll() async -> LXUpdateCheckResult {
        await checkForUpdates()
    }

    /// The once-per-launch background update check, called after
    /// `refresh()` at startup. Later calls are no-ops — the user
    /// can always run "Update All" from settings.
    func startupUpdateCheck() async {
        guard !didRunStartupUpdateCheck else { return }
        didRunStartupUpdateCheck = true
        _ = await checkForUpdates()
    }

    /// One check pass: download every candidate in parallel,
    /// install the newer scripts, record every check. Downloads
    /// are the only parallel part — a script is installed (and
    /// its session reloaded) by the task that downloaded it, and
    /// the library actor serializes the metadata writes.
    private func runUpdateCheck() async -> LXUpdateCheckResult {
        let all = await library.loadAll()
        let candidates = all.filter { !$0.updateURL.isEmpty }
        let outcomes = await withTaskGroup(of: LXUpdateCheckOutcome.self) { group in
            for source in candidates {
                group.addTask {
                    await self.checkOne(source)
                }
            }
            var collected: [LXUpdateCheckOutcome] = []
            for await outcome in group {
                collected.append(outcome)
            }
            return collected
        }
        var result = LXUpdateCheckResult(checkedAt: Date())
        for outcome in outcomes {
            switch outcome {
            case .updated: result.updated += 1
            case .upToDate: result.upToDate += 1
            case .failed: result.failed += 1
            }
        }
        sources = await library.loadAll()
        return result
    }

    /// Download one source and install it when it is newer.
    /// Every outcome records the check time on the record, so the
    /// settings detail shows when each source was last checked.
    private func checkOne(_ source: LXSource) async -> LXUpdateCheckOutcome {
        let text: String
        do {
            text = try await downloadScript(from: source.updateURL)
        } catch {
            _ = try? await library.recordUpdateCheck(id: source.id)
            return .failed
        }
        let newInfo = LXSourceInfo.parseHeader(script: text)
        let newChecksum = lxChecksum(Data(text.utf8))
        guard LXSourceInfo.isUpdate(
            newVersion: newInfo.version, newChecksum: newChecksum,
            oldVersion: source.info.version, oldChecksum: source.checksum
        ) else {
            _ = try? await library.recordUpdateCheck(id: source.id)
            return .upToDate
        }
        await runtime.drop(sourceID: source.id)
        do {
            let declared = try await runtime.load(source: source, script: text)
            _ = try await library.update(id: source.id, script: text, sources: encodeDeclared(declared))
            return .updated
        } catch {
            _ = try? await library.recordUpdateCheck(id: source.id)
            return .failed
        }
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

    /// Pure encoding — touches no actor state — so the parallel
    /// `withTaskGroup` loads in `refresh()` can call it from a
    /// background executor. (Build #305 failed here: `refresh()`'s
    /// `group.addTask` closure is not main-actor-isolated, and
    /// `encodeDeclared` was main-actor-isolated through the class.)
    private nonisolated func encodeDeclared(_ declared: [LXSourceKey: [LXQuality]]) -> [String: [String]] {
        var out: [String: [String]] = [:]
        for (key, qualities) in declared {
            out[key.rawValue] = qualities.map(\.rawValue)
        }
        return out
    }
}
