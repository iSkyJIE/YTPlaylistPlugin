import Foundation
import JavaScriptCore

// MARK: - Extension runtime (Yingxia `MusicExtensions` runtime, adapted)
//
// Runs user-imported `.ext` extension scripts in JavaScriptCore.
// The `ext` object the scripts see is the fresh-written prelude in
// `ExtHostAPI.swift`; this file is the native half: one `JSContext`
// per loaded script, the `__hostHttpSync` bridge (synchronous HTTP
// through the host's URLSession), and the session lifetime rules
// (max 3 sessions LRU, 10 s load, 7.5 s call).
//
// Threading: a `JSContext` is not thread-safe, so each session owns
// a serial queue and every evaluation happens on it. A runaway
// script can only block its own session's queue - the call timeout
// drops that session and the next call starts fresh.
// `ExtRuntime` itself is `@MainActor` (its callers - the extension
// store, the provider - are main-actor isolated).
//
// Security: extensions are third-party code and only run after the
// user explicitly imports them. `console` is silenced, the script
// gets no file-system access, and all network goes through the
// host's `URLSession` via `__hostHttpSync`. A script's own error
// text is never logged or shown - it may contain its API addresses
// or keys. The contract is synchronous (see ExtHostAPI.swift): an
// extension's `search` / `getUrl` must return values directly, not
// Promises - the Swift side reads the answer in the same
// evaluation.

/// Weak holder for a session, safe to capture in @Sendable
/// closures: the box itself only carries a weak reference (the
/// #72 lesson - never capture the session or its URLSession
/// directly in a @Sendable closure).
private final class WeakExtSessionBox: @unchecked Sendable {
    weak var session: ExtSession?
    init(_ session: ExtSession) { self.session = session }
}

final class ExtSession {
    let sourceID: String
    let script: String
    let queue: DispatchQueue
    let context: JSContext
    private let httpSession: URLSession
    /// The LX Music bridge for `ext.lx.request` (nil = no LX
    /// sources wired; the script's `lx` call then fails).
    private let lxBridge: ExtLXBridge?

    /// State guarded by `stateLock`, always taken briefly and
    /// never while calling back into JS.
    private let stateLock = NSLock()
    private var _invalid = false
    private var _lastUsed = Date()
    private var _platforms: [MusicPlatform] = []

    var invalid: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return _invalid
    }

    var platforms: [MusicPlatform] {
        stateLock.lock(); defer { stateLock.unlock() }
        return _platforms
    }

    func touch() {
        stateLock.lock(); defer { stateLock.unlock() }
        _lastUsed = Date()
    }

    func lastUsed() -> Date {
        stateLock.lock(); defer { stateLock.unlock() }
        return _lastUsed
    }

    func setPlatforms(_ platforms: [MusicPlatform]) {
        stateLock.lock(); defer { stateLock.unlock() }
        _platforms = platforms
    }

    /// Mark dead. The context itself is dropped by whoever held
    /// the session.
    func invalidate() {
        stateLock.lock()
        _invalid = true
        stateLock.unlock()
    }

    init(sourceID: String, script: String, httpSession: URLSession, lxBridge: ExtLXBridge? = nil) {
        self.sourceID = sourceID
        self.script = script
        self.httpSession = httpSession
        self.lxBridge = lxBridge
        self.queue = DispatchQueue(label: "com.aloha.ext.\(sourceID)")
        self.context = JSContext()!
        // The __host bridge: synchronous HTTP through URLSession.
        // Installed before the prelude evaluates, so `ext.http`
        // works from the first line of the extension script.
        let box = WeakExtSessionBox(self)
        let httpSync: @convention(block) (String) -> String = { requestJSON in
            guard let session = box.session, !session.invalid else {
                return "{\"status\":0,\"body\":\"\",\"error\":\"session gone\"}"
            }
            return session.httpSync(requestJSON: requestJSON)
        }
        context.setObject(httpSync, forKeyedSubscript: "__hostHttpSync" as NSString)
        // The __hostLxSync bridge: an LX Music ask through the
        // bridge (see `lxSync`). Installed beside the HTTP bridge
        // so `ext.lx` works from the first line too.
        let lxSyncBlock: @convention(block) (String) -> String = { requestJSON in
            guard let session = box.session, !session.invalid else {
                return "{\"value\":null,\"error\":\"session gone\"}"
            }
            return session.lxSync(requestJSON: requestJSON)
        }
        context.setObject(lxSyncBlock, forKeyedSubscript: "__hostLxSync" as NSString)
        // The prelude is small (~1.5 KB) and evaluates in
        // milliseconds; the extension script itself evaluates
        // asynchronously on the session queue (see load).
        _ = context.evaluateScript(extHostPrelude)
        context.exception = nil
    }

    /// Evaluate a script in this session's context. Must only be
    /// called on `queue` (a JSContext is not thread-safe). Returns
    /// nil when the evaluation threw - the error text is swallowed
    /// (it may contain the script's API addresses or keys).
    @discardableResult
    func evaluate(_ script: String) -> JSValue? {
        let value = context.evaluateScript(script)
        if context.exception != nil {
            context.exception = nil
            return nil
        }
        return value
    }

    /// Synchronous HTTP for the `__hostHttpSync` bridge: parse the
    /// request JSON, run it on URLSession, wait (at most 10 s) and
    /// answer with `{status, body, error}` JSON. Runs on the
    /// session queue - blocking it is fine, it is dedicated to
    /// this session.
    func httpSync(requestJSON: String) -> String {
        var status = 0
        var body = ""
        var errorText: String? = nil
        guard let data = requestJSON.data(using: .utf8),
              let req = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let urlString = req["url"] as? String,
              let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return "{\"status\":0,\"body\":\"\",\"error\":\"bad request\"}"
        }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = (req["method"] as? String) ?? "GET"
        if let headers = req["headers"] as? [String: String] {
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        }
        if let bodyText = req["body"] as? String { request.httpBody = Data(bodyText.utf8) }
        request.setValue("AlohaMusic/1.0", forHTTPHeaderField: "User-Agent")
        let semaphore = DispatchSemaphore(value: 0)
        let task = httpSession.dataTask(with: request) { data, response, error in
            defer { semaphore.signal() }
            if let error {
                errorText = error.localizedDescription
                return
            }
            status = (response as? HTTPURLResponse)?.statusCode ?? 0
            body = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }
        task.resume()
        _ = semaphore.wait(timeout: .now() + 10)
        let answer: [String: Any] = ["status": status, "body": body, "error": errorText as Any]
        guard let answerData = try? JSONSerialization.data(withJSONObject: answer),
              let answerText = String(data: answerData, encoding: .utf8) else {
            return "{\"status\":0,\"body\":\"\",\"error\":\"encode failed\"}"
        }
        return answerText
    }

    /// Synchronous LX Music ask for the `__hostLxSync` bridge:
    /// parse `{event, data, options}`, run it through the bridge,
    /// wait (at most 10 s — the same bound as `httpSync`) and
    /// answer with `{value, error}` JSON. Runs on the session
    /// queue — blocking it is fine, it is dedicated to this
    /// session. The bridge's ask runs in a Task (it hops to the
    /// main actor for the LX store); the session queue is never
    /// what it waits on, so this cannot deadlock.
    func lxSync(requestJSON: String) -> String {
        func fail(_ message: String) -> String {
            "{\"value\":null,\"error\":\"\(message)\"}"
        }
        guard let bridge = lxBridge else { return fail("no lx bridge") }
        guard let data = requestJSON.data(using: .utf8),
              let req = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let event = req["event"] as? String else {
            return fail("bad request")
        }
        let dataDict = req["data"] as? [String: Any] ?? [:]
        let optionsDict = req["options"] as? [String: Any] ?? [:]
        // A box, not captured locals: the Task below is @Sendable.
        final class LxSyncBox: @unchecked Sendable {
            var value: String?
            var failed = false
        }
        let box = LxSyncBox()
        let semaphore = DispatchSemaphore(value: 0)
        Task {
            do {
                box.value = try await bridge.request(event: event, data: dataDict, options: optionsDict)
            } catch {
                box.failed = true
            }
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 10)
        if let value = box.value, let encoded = try? JSONSerialization.data(withJSONObject: value),
           let text = String(data: encoded, encoding: .utf8) {
            return "{\"value\":\(text),\"error\":null}"
        }
        return fail("lx failed")
    }
}

@MainActor
final class ExtRuntime {
    /// The LX Music bridge for `ext.lx.request` (set by the
    /// extension store; nil = no LX sources wired).
    var lxBridge: ExtLXBridge?

    static let maxSessions = 3
    /// How long `load` waits for the script to register.
    static let loadTimeout: TimeInterval = 10
    /// How long one `search` / `getUrl` call may take.
    static let callTimeout: TimeInterval = 7.5

    private let httpSession = URLSession(configuration: .ephemeral)
    private var sessions: [String: ExtSession] = [:]

    /// Load an extension script: evaluate the prelude (at session
    /// creation) + the script, then read what it registered.
    /// Returns the platforms the script declared (empty means it
    /// registered nothing usable - the caller treats that as "not
    /// loaded"). A loaded session is reused; a dead one is rebuilt.
    func load(ext: MusicExtension, script: String) async throws -> [MusicPlatform] {
        if let session = sessions[ext.id], !session.invalid {
            session.touch()
            return session.platforms
        }
        let session = ExtSession(sourceID: ext.id, script: script, httpSession: httpSession, lxBridge: lxBridge)
        sessions[ext.id] = session
        evictExcess()
        do {
            let platforms: [MusicPlatform] = try await withTimeout(seconds: Self.loadTimeout) { resume in
                let box = WeakExtSessionBox(session)
                session.queue.async {
                    guard let session = box.session else { return }
                    session.evaluate(script)
                    let registered = session.evaluate("ext._registered()")?.toBool() ?? false
                    guard registered else {
                        resume(.failure(SourceError.invalidResponse("Extension: not registered")))
                        return
                    }
                    let platformsJSON = session.evaluate("ext._platforms()")?.toString() ?? "[]"
                    resume(.success(Self.parsePlatforms(platformsJSON)))
                }
            }
            session.setPlatforms(platforms)
            session.touch()
            return platforms
        } catch {
            session.invalidate()
            sessions.removeValue(forKey: ext.id)
            throw error
        }
    }

    /// Ask a loaded extension to search. The answer is a JSON
    /// array of track objects (`id` / `title` / `artist` /
    /// `duration` seconds / `cover` / `album`). A script's own
    /// error text is never surfaced.
    func search(ext: MusicExtension, keyword: String) async throws -> [PlaylistTrack] {
        guard let session = sessions[ext.id], !session.invalid else {
            throw SourceError.noChannels
        }
        session.touch()
        let answer: String? = try await withTimeout(seconds: Self.callTimeout) { resume in
            let box = WeakExtSessionBox(session)
            session.queue.async {
                guard let session = box.session else { return }
                session.context.setObject(keyword, forKeyedSubscript: "__extArg" as NSString)
                let value = session.evaluate("ext._search(__extArg)")
                resume(.success(value?.toString()))
            }
        }
        guard let answer, let data = answer.data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw SourceError.noResource
        }
        return list.compactMap { Self.track(from: $0) }
    }

    /// Ask a loaded extension for an audio address. The answer
    /// must be an http(s) URL string, at most 2048 characters, or
    /// the lookup fails with `.noResource`.
    func getUrl(ext: MusicExtension, id: String, quality: MusicAudioQuality) async throws -> String {
        guard let session = sessions[ext.id], !session.invalid else {
            throw SourceError.noChannels
        }
        session.touch()
        let answer: String? = try await withTimeout(seconds: Self.callTimeout) { resume in
            let box = WeakExtSessionBox(session)
            session.queue.async {
                guard let session = box.session else { return }
                session.context.setObject(id, forKeyedSubscript: "__extArg" as NSString)
                let value = session.evaluate("ext._getUrl(__extArg, '\(quality.rawValue)')")
                resume(.success(value?.toString()))
            }
        }
        guard let answer, answer != "null",
              let data = answer.data(using: .utf8),
              let urlString = try? JSONSerialization.jsonObject(with: data) as? String,
              urlString.count <= 2048, playableURL(urlString) != nil else {
            throw SourceError.noResource
        }
        return urlString
    }

    /// Drop an extension's session (after an update, a delete, or
    /// a timeout - the next call starts it fresh).
    func drop(extID: String) {
        sessions[extID]?.invalidate()
        sessions.removeValue(forKey: extID)
    }

    // MARK: Private

    private func evictExcess() {
        while sessions.count > Self.maxSessions {
            guard let oldest = sessions.values.min(by: { $0.lastUsed() < $1.lastUsed() }) else { return }
            oldest.invalidate()
            sessions.removeValue(forKey: oldest.sourceID)
        }
    }

    /// One-shot resume box for `withTimeout` below. A nested type
    /// (a local type cannot be declared in a generic function):
    /// the cancellation handler runs outside the continuation
    /// closure and may fire before the continuation exists (an
    /// already-cancelled task), so the box buffers the cancel and
    /// delivers it when the resume is set.
    private final class OneShotResumeBox<T>: @unchecked Sendable {
        let gate = NSLock()
        var resume: ((Result<T, Error>) -> Void)?
        var cancelled = false
        func setResume(_ resume: @escaping (Result<T, Error>) -> Void) {
            gate.lock()
            self.resume = resume
            let wasCancelled = cancelled
            gate.unlock()
            if wasCancelled { resume(.failure(SourceError.cancelled)) }
        }
        func cancel() {
            gate.lock()
            cancelled = true
            let resume = self.resume
            gate.unlock()
            resume?(.failure(SourceError.cancelled))
        }
    }

    /// Run `setResume` and wait for it to be called, or throw
    /// `.timeout` after `seconds`. The resume is one-shot: the
    /// first call wins, later calls are ignored.
    ///
    /// Cancellation (1.0.70): the wait also ends when the task is
    /// cancelled — the resume fires `.cancelled` at once instead
    /// of waiting for the timeout. Without this, a cancelled wave
    /// (1.0.68's first-wins `cancelAll`) waited for the call's own
    /// 7.5 s timeout before the group could exit, so every song
    /// waited for the slowest route. The timeout task keeps
    /// sleeping after a cancel, but its resume is a no-op by then.
    private func withTimeout<T>(
        seconds: TimeInterval,
        setResume: (@escaping (Result<T, Error>) -> Void) -> Void
    ) async throws -> T {
        let box = OneShotResumeBox<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                var resumed = false
                let gate = NSLock()
                let resumeOnce: (Result<T, Error>) -> Void = { result in
                    gate.lock()
                    defer { gate.unlock() }
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume(with: result)
                }
                box.setResume(resumeOnce)
                setResume(resumeOnce)
                Task {
                    try? await Task.sleep(for: .seconds(seconds))
                    resumeOnce(.failure(SourceError.timeout))
                }
            }
        } onCancel: {
            box.cancel()
        }
    }

    /// Declared platforms from the script's `_platforms()` JSON.
    /// Only values that map to a known platform count; an empty
    /// list means the script registered nothing usable.
    static func parsePlatforms(_ json: String) -> [MusicPlatform] {
        guard let data = json.data(using: .utf8),
              let names = try? JSONSerialization.jsonObject(with: data) as? [String] else {
            return []
        }
        return names.compactMap { MusicPlatform(rawValue: $0) }
    }

    /// One track object from an extension's search answer. Pure.
    static func track(from object: [String: Any]) -> PlaylistTrack? {
        guard let id = object.jsonString("id"), !id.isEmpty,
              let title = object.jsonString("title"), !title.isEmpty else { return nil }
        let duration = object.jsonDouble("duration")
        return PlaylistTrack(
            videoId: id,
            title: title,
            artist: object.jsonString("artist"),
            durationSeconds: duration,
            coverURLString: object.jsonString("cover"),
            source: .ext,
            catalogIDs: [.ext: id],
            album: object.jsonString("album")
        )
    }
}
