import Foundation
import JavaScriptCore
import CommonCrypto
import Compression
import CryptoKit
import Security

// MARK: - LX source runtime (Yingxia `LXSourceRuntime` / `ScriptSession`)
//
// Runs community LX `.js` source scripts in JavaScriptCore and
// answers `musicUrl` lookups for them. The `lx` object the scripts
// see is the fresh-written prelude in `LXHostAPI.swift`; this file
// is the native half: one `JSContext` per loaded script, the
// `__host` bridge (HTTP / crypto / timers), and the session
// lifetime rules (no session cap — every imported source stays
// live, Jack's rule 2026-12-09; 20 s load, 7.5 s lookup).
//
// Threading: a `JSContext` is not thread-safe, so each session owns
// a serial queue and every evaluation happens on it. A runaway
// script can only block its own session's queue — the lookup
// timeout drops that session and the next call starts fresh.
// `JSCSourceRuntime` is a plain actor (Yingxia `LXSourceRuntime`,
// `MusicLXSources.swift:289`), NOT `@MainActor`: a cold load used
// to evaluate the 18 KB prelude and the whole-script info
// assignment with `queue.sync` on the MainActor, freezing every
// tap-to-play for seconds until the loads finished. On this actor
// those waits block a pool thread instead, and the main thread
// stays free. The session's cross-thread state (HTTP states,
// timers, the inited signal) is guarded by its own lock.
//
// Security (see docs/YINGXIA-SOURCES-PLAN.md §8.3): scripts are
// third-party code and only run after the user explicitly imports
// them. `console` is silenced, the script gets no file-system
// access, and all network goes through the host's `URLSession`
// via `__host`. A script's own error text is never logged or
// shown — it may contain its API addresses or keys.

/// One loaded script: its context, its serial queue, and the
/// `__host` bridge state. All JavaScript evaluation happens on
/// `queue`; everything else that crosses threads is lock-guarded.
/// Weak holder for a session, safe to capture in @Sendable
/// closures: the session's cross-thread state is lock-guarded,
/// and the box itself only carries a weak reference.
private final class WeakSessionBox: @unchecked Sendable {
    weak var session: JSCSourceSession?
    init(_ session: JSCSourceSession) { self.session = session }
}

final class JSCSourceSession {
    let sourceID: String
    let script: String
    let info: LXSourceInfo
    let queue: DispatchQueue
    let context: JSContext
    private let httpSession: URLSession

    /// State that crosses threads (session queue, URLSession
    /// callbacks, main actor): guarded by `stateLock`, always
    /// taken briefly and never while calling back into JS.
    private let stateLock = NSLock()
    private var _invalid = false
    private var _declared: [LXSourceKey: [LXQuality]] = [:]
    private var _initedResume: ((Result<[String: Any], Error>) -> Void)?
    private var _httpRequests: [String: HTTPRequestState] = [:]
    private var _httpSeq = 0
    private var _timers: [Double: DispatchWorkItem] = [:]
    private var _timerSeq: Double = 0

    private final class HTTPRequestState {
        var task: URLSessionDataTask?
        var data: Data?
        var response: HTTPURLResponse?
        var error: Error?
        var done = false
    }

    var invalid: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return _invalid
    }

    var declared: [LXSourceKey: [LXQuality]] {
        stateLock.lock(); defer { stateLock.unlock() }
        return _declared
    }

    /// Whether the prelude evaluated cleanly (`lx` exists).
    /// Checked at load time so a broken prelude fails fast
    /// instead of timing out after 20 s of silence.
    private(set) var preludeOK = false

    init(sourceID: String, script: String, info: LXSourceInfo, httpSession: URLSession) {
        self.sourceID = sourceID
        self.script = script
        self.info = info
        self.httpSession = httpSession
        self.queue = DispatchQueue(label: "com.aloha.lx.\(sourceID)")
        self.context = JSContext()!
        setupContext()
    }

    func setDeclared(_ declared: [LXSourceKey: [LXQuality]]) {
        stateLock.lock(); defer { stateLock.unlock() }
        _declared = declared
    }

    /// Mark dead and cancel everything pending (timers, HTTP).
    /// The context itself is dropped by whoever held the session.
    func invalidate() {
        stateLock.lock()
        _invalid = true
        let timers = _timers
        let requests = _httpRequests
        _timers = [:]
        _httpRequests = [:]
        _initedResume = nil
        stateLock.unlock()
        for work in timers.values { work.cancel() }
        for state in requests.values { state.task?.cancel() }
    }

    /// The one-shot resume for the load's inited wait, or nil when
    /// it was already consumed.
    func takeInitedResume() -> ((Result<[String: Any], Error>) -> Void)? {
        stateLock.lock(); defer { stateLock.unlock() }
        let resume = _initedResume
        _initedResume = nil
        return resume
    }

    func setInitedResume(_ resume: @escaping (Result<[String: Any], Error>) -> Void) {
        stateLock.lock(); defer { stateLock.unlock() }
        _initedResume = resume
    }

    func signalInited(_ payload: [String: Any]) {
        takeInitedResume()?(.success(payload))
    }

    // MARK: - Context setup (runs once, on `queue`)

    private func setupContext() {
        queue.sync {
            context.exceptionHandler = { _, exception in
                // Logged only as "script error": the exception text
                // is the script's own and may contain its internals.
                _ = exception
            }
            let hostBlock: @convention(block) (String, String) -> String = { [weak self] op, payload in
                guard let self else { return "null" }
                return self.handleHost(op: op, payload: payload)
            }
            context.setObject(hostBlock, forKeyedSubscript: "__host" as NSString)
            let timerBlock: @convention(block) (JSValue, Double, Bool) -> Double = { [weak self] fn, ms, repeats in
                guard let self else { return 0 }
                return self.scheduleTimer(fn: fn, milliseconds: ms, repeats: repeats)
            }
            context.setObject(timerBlock, forKeyedSubscript: "__hostTimer" as NSString)
            let clearBlock: @convention(block) (Double) -> Void = { [weak self] id in
                self?.cancelTimer(id: id)
            }
            context.setObject(clearBlock, forKeyedSubscript: "__hostClearTimer" as NSString)
            context.evaluateScript(LXHostAPI.prelude)
            if let lx = context.objectForKeyedSubscript("lx"), !lx.isUndefined {
                preludeOK = true
            }
        }
    }

    /// Evaluate a script on the session queue. The caller decides
    /// sync vs async: the trusted prelude and the `currentScriptInfo`
    /// assignment are sync; the untrusted source script is async so
    /// a runaway loop cannot block the caller past the load timeout.
    func evaluate(_ script: String, async: Bool) {
        if async {
            queue.async { [weak self] in
                self?.context.evaluateScript(script)
            }
        } else {
            _ = queue.sync { [weak self] in
                self?.context.evaluateScript(script)
            }
        }
    }

    // MARK: - Timers (called from JS, on `queue`)

    private func scheduleTimer(fn: JSValue, milliseconds: Double, repeats: Bool) -> Double {
        stateLock.lock()
        _timerSeq += 1
        let id = _timerSeq
        stateLock.unlock()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            fn.call(withArguments: [])
            if repeats {
                self.rescheduleTimer(id: id, fn: fn, milliseconds: milliseconds)
            } else {
                self.cancelTimer(id: id)
            }
        }
        stateLock.lock()
        _timers[id] = work
        stateLock.unlock()
        queue.asyncAfter(deadline: .now() + .milliseconds(max(0, Int(milliseconds))), execute: work)
        return id
    }

    private func rescheduleTimer(id: Double, fn: JSValue, milliseconds: Double) {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            fn.call(withArguments: [])
            self.rescheduleTimer(id: id, fn: fn, milliseconds: milliseconds)
        }
        stateLock.lock()
        // A cancelled timer must not come back.
        guard _timers[id] != nil else { stateLock.unlock(); return }
        _timers[id] = work
        stateLock.unlock()
        queue.asyncAfter(deadline: .now() + .milliseconds(max(0, Int(milliseconds))), execute: work)
    }

    private func cancelTimer(id: Double) {
        stateLock.lock()
        let work = _timers.removeValue(forKey: id)
        stateLock.unlock()
        work?.cancel()
    }

    // MARK: - __host bridge (called from JS, on `queue`)

    private func handleHost(op: String, payload: String) -> String {
        let json = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any] ?? [:]
        switch op {
        case "httpStart": return jsonString(httpStart(json))
        case "httpPoll": return httpPoll(json["id"] as? String ?? "")
        case "httpCancel":
            httpCancel(json["id"] as? String ?? "")
            return "null"
        case "crypto": return jsonString(crypto(json))
        case "module": return jsonString(module(json["name"] as? String ?? ""))
        case "inited":
            signalInited(json)
            return "null"
        default:
            return jsonString(["error": "unknown host op"])
        }
    }

    private func jsonString(_ value: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value),
              let text = String(data: data, encoding: .utf8) else { return "null" }
        return text
    }

    // MARK: HTTP (httpStart / httpPoll / httpCancel)

    private func httpStart(_ payload: [String: Any]) -> [String: Any] {
        guard let urlString = payload["url"] as? String,
              let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return ["error": "bad url"]
        }
        var request = URLRequest(url: url)
        request.httpMethod = (payload["method"] as? String ?? "GET").uppercased()
        let timeoutMs = (payload["timeout"] as? NSNumber)?.doubleValue ?? 8000
        request.timeoutInterval = max(1, min(timeoutMs, 8000) / 1000)
        for (name, value) in (payload["headers"] as? [String: Any] ?? [:]) {
            if let value = value as? String {
                request.setValue(value, forHTTPHeaderField: name)
            }
        }
        if let body = payload["body"] as? String {
            request.httpBody = Data(body.utf8)
        } else if let base64 = payload["bodyBase64"] as? String,
                  let body = Data(base64Encoded: base64) {
            request.httpBody = body
        }
        stateLock.lock()
        _httpSeq += 1
        let id = "req-\(_httpSeq)"
        let state = HTTPRequestState()
        _httpRequests[id] = state
        stateLock.unlock()
        let task = httpSession.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            self.stateLock.lock()
            state.data = data
            state.response = response as? HTTPURLResponse
            state.error = error
            state.done = true
            self.stateLock.unlock()
        }
        state.task = task
        task.resume()
        return ["id": id]
    }

    private func httpPoll(_ id: String) -> String {
        stateLock.lock()
        guard let state = _httpRequests[id] else { stateLock.unlock(); return "null" }
        guard state.done else { stateLock.unlock(); return "null" }
        _httpRequests.removeValue(forKey: id)
        let data = state.data
        let response = state.response
        let error = state.error
        stateLock.unlock()
        if let error {
            _ = error
            return jsonString(["code": 0, "failed": "network error"])
        }
        guard let response, let data else {
            return jsonString(["code": 0, "failed": "network error"])
        }
        var headers: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            headers[String(describing: key)] = String(describing: value)
        }
        return jsonString([
            "code": response.statusCode,
            "headers": headers,
            "base64": data.base64EncodedString(),
        ])
    }

    private func httpCancel(_ id: String) {
        stateLock.lock()
        let state = _httpRequests.removeValue(forKey: id)
        stateLock.unlock()
        state?.task?.cancel()
    }

    // MARK: Crypto (crypto op)

    private func crypto(_ payload: [String: Any]) -> [String: Any] {
        switch payload["op"] as? String {
        case "aes":
            guard let mode = payload["mode"] as? String,
                  let keyB64 = payload["key"] as? String,
                  let dataB64 = payload["data"] as? String,
                  let key = Data(base64Encoded: keyB64),
                  let data = Data(base64Encoded: dataB64) else {
                return ["error": "bad aes args"]
            }
            let iv = (payload["iv"] as? String).flatMap { Data(base64Encoded: $0) }
            guard let out = Self.aesEncrypt(mode: mode, key: key, iv: iv, data: data) else {
                return ["error": "aes failed"]
            }
            return ["base64": out.base64EncodedString()]
        case "rsaRaw":
            guard let keyPEM = payload["key"] as? String,
                  let dataB64 = payload["data"] as? String,
                  let data = Data(base64Encoded: dataB64),
                  let out = Self.rsaRawEncrypt(keyPEM: keyPEM, data: data) else {
                return ["error": "rsa failed"]
            }
            return ["base64": out.base64EncodedString()]
        case "random":
            let size = (payload["size"] as? NSNumber)?.intValue ?? 0
            guard size > 0, size <= 1024 else { return ["error": "bad random size"] }
            var bytes = Data(count: size)
            let status = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, size, $0.baseAddress!) }
            guard status == errSecSuccess else { return ["error": "random failed"] }
            return ["base64": bytes.base64EncodedString()]
        case "md5":
            let data: Data?
            if payload["binary"] as? Bool == true {
                data = (payload["data"] as? String).flatMap { Data(base64Encoded: $0) }
            } else {
                data = (payload["data"] as? String).map { Data($0.utf8) }
            }
            guard let data else { return ["error": "bad md5 args"] }
            return ["hex": Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()]
        case "inflate":
            guard let dataB64 = payload["data"] as? String,
                  let data = Data(base64Encoded: dataB64),
                  let out = Self.zlibInflate(data) else {
                return ["error": "inflate failed"]
            }
            return ["base64": out.base64EncodedString()]
        case "deflate":
            guard let dataB64 = payload["data"] as? String,
                  let data = Data(base64Encoded: dataB64),
                  let out = Self.zlibDeflate(data) else {
                return ["error": "deflate failed"]
            }
            return ["base64": out.base64EncodedString()]
        default:
            return ["error": "unknown crypto op"]
        }
    }

    private func module(_ name: String) -> [String: Any] {
        switch name {
        case "lx://info":
            return [
                "name": info.name,
                "version": info.version,
                "author": info.author,
                "homepage": info.homepage,
                "description": info.description,
            ]
        case "lx://script":
            return ["script": script]
        default:
            return ["error": "unknown module"]
        }
    }

    // MARK: - Crypto primitives (pure functions, no JS)

    /// AES-ECB / AES-CBC with PKCS7 padding (CommonCrypto).
    /// `mode` is "aes-128-ecb" / "aes-256-cbc" and friends.
    static func aesEncrypt(mode: String, key: Data, iv: Data?, data: Data) -> Data? {
        let parts = mode.split(separator: "-")
        guard parts.count == 3, parts[0] == "aes",
              let bits = Int(parts[1]), [128, 192, 256].contains(bits),
              key.count == bits / 8 else { return nil }
        let isECB = parts[2] == "ecb"
        guard isECB || parts[2] == "cbc" else { return nil }
        let ivData = isECB ? Data() : (iv ?? Data(repeating: 0, count: kCCBlockSizeAES128))
        guard isECB || ivData.count == kCCBlockSizeAES128 else { return nil }
        var out = Data(count: data.count + kCCBlockSizeAES128)
        var outLen = 0
        // `out.count` must not be read inside the closure: the
        // buffer is exclusively borrowed there, so hoist it.
        let outCapacity = out.count
        let status = out.withUnsafeMutableBytes { outPtr in
            data.withUnsafeBytes { dataPtr in
                key.withUnsafeBytes { keyPtr in
                    ivData.withUnsafeBytes { ivPtr in
                        CCCrypt(
                            CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(isECB ? (kCCOptionECBMode | kCCOptionPKCS7Padding) : kCCOptionPKCS7Padding),
                            keyPtr.baseAddress, key.count,
                            isECB ? nil : ivPtr.baseAddress,
                            dataPtr.baseAddress, data.count,
                            outPtr.baseAddress, outCapacity, &outLen)
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        out.count = outLen
        return out
    }

    /// Raw RSA encryption (no padding) with a PEM public key, as
    /// LX sources use it. Returns nil for anything unparseable.
    static func rsaRawEncrypt(keyPEM: String, data: Data) -> Data? {
        let lines = keyPEM.components(separatedBy: .newlines)
            .filter { !$0.hasPrefix("-----") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let der = Data(base64Encoded: lines.joined()) else { return nil }
        let attrs: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPublic,
        ]
        var error: Unmanaged<CFError>?
        guard let secKey = SecKeyCreateWithData(der as CFData, attrs as CFDictionary, &error) else { return nil }
        guard let out = SecKeyCreateEncryptedData(secKey, .rsaEncryptionRaw, data as CFData, &error) else { return nil }
        return out as Data
    }

    /// zlib inflate via the Compression framework. The output
    /// buffer grows until the data fits (or 16 MB, then it gives
    /// up — this op is rare in sources).
    static func zlibInflate(_ data: Data) -> Data? {
        var size = max(data.count * 4, 4096)
        while size <= 16 * 1024 * 1024 {
            var out = Data(count: size)
            let written = withDataPointer(data) { src in
                out.withUnsafeMutableBytes { outPtr in
                    compression_decode_buffer(outPtr.baseAddress!, size, src, data.count, nil, COMPRESSION_ZLIB)
                }
            }
            if written > 0 {
                out.count = written
                return out
            }
            size *= 2
        }
        return nil
    }

    /// zlib deflate via the Compression framework.
    static func zlibDeflate(_ data: Data) -> Data? {
        var size = max(data.count, 1024)
        while size <= 16 * 1024 * 1024 {
            var out = Data(count: size)
            let written = withDataPointer(data) { src in
                out.withUnsafeMutableBytes { outPtr in
                    compression_encode_buffer(outPtr.baseAddress!, size, src, data.count, nil, COMPRESSION_ZLIB)
                }
            }
            if written > 0 {
                out.count = written
                return out
            }
            size *= 2
        }
        return nil
    }

    /// A non-nil pointer to a Data's bytes, even when it is empty
    /// (the compression functions still want a valid pointer when
    /// the length is 0).
    private static func withDataPointer<T>(_ data: Data, _ body: (UnsafePointer<UInt8>) -> T) -> T {
        if data.isEmpty {
            var dummy: UInt8 = 0
            return withUnsafePointer(to: &dummy) { body($0) }
        }
        return data.withUnsafeBytes { body($0.baseAddress!.assumingMemoryBound(to: UInt8.self)) }
    }
}

// MARK: - Runtime (session cache + load / lookup)

/// Loads LX source scripts and answers `musicUrl` lookups. There
/// is no session cap: every imported source keeps a live session
/// (Jack's rule 2026-12-09 — "imported how many, usable how many";
/// Yingxia caps at 3, this plugin deliberately does not). A
/// session that fails to load is dropped — the next call starts
/// it fresh.
///
/// A plain actor, mirroring Yingxia's `LXSourceRuntime`
/// (`MusicLXSources.swift:289`): script start and evaluation run
/// off the main thread, so a cold load never freezes tap-to-play.
actor JSCSourceRuntime {
    /// How long `load` waits for the script's `inited`.
    static let loadTimeout: TimeInterval = 20
    /// How long one `musicUrl` lookup may take.
    static let lookupTimeout: TimeInterval = 7.5

    private let httpSession = URLSession(configuration: .ephemeral)
    private var sessions: [String: JSCSourceSession] = [:]
    /// Loads already running for a source id. Two callers asking
    /// for the same cold source share one load instead of each
    /// building a session and racing to store it — the second
    /// would otherwise see a live-but-uninited session and read
    /// its (still empty) declared platforms.
    private var loadingTasks: [String: Task<[LXSourceKey: [LXQuality]], Error>] = [:]

    /// Fetches a source's script text on demand (set by the source
    /// store, which owns the library): given a source id, the live
    /// record and its script, or nil when the source is gone or
    /// disabled. Used by `musicUrl` to reload a missing session
    /// instead of failing with `.noChannels`.
    ///
    /// The loader lives in a lock-guarded box, not an
    /// actor-isolated property: the store wires it in `init`,
    /// which cannot await. It is written once on the MainActor
    /// before the runtime escapes, then only read from this
    /// actor; the closure itself is `@MainActor`, so calling it
    /// hops back to the main thread.
    private final class ScriptLoaderBox: @unchecked Sendable {
        private let lock = NSLock()
        private var loader: (@MainActor (String) async -> (LXSource, String)?)?
        func set(_ loader: (@MainActor (String) async -> (LXSource, String)?)?) {
            lock.lock(); defer { lock.unlock() }
            self.loader = loader
        }
        func take() -> (@MainActor (String) async -> (LXSource, String)?)? {
            lock.lock(); defer { lock.unlock() }
            return loader
        }
    }
    private let loaderBox = ScriptLoaderBox()

    /// Set the on-demand script fetcher (see above). Nonisolated
    /// so the store can call it from `init`.
    nonisolated func setScriptLoader(_ loader: (@MainActor (String) async -> (LXSource, String)?)?) {
        loaderBox.set(loader)
    }

    /// Load a source script: evaluate the prelude (once, at
    /// session creation) + the script, then wait for its `inited`.
    /// Returns the platforms/qualities the script declared. A
    /// loaded session is reused; a dead one is rebuilt. Two
    /// concurrent loads of the same source share one task (see
    /// `loadingTasks`).
    func load(source: LXSource, script: String) async throws -> [LXSourceKey: [LXQuality]] {
        if let session = sessions[source.id], !session.invalid {
            return session.declared
        }
        if let inFlight = loadingTasks[source.id] {
            // (1.0.73) Awaiting a task's value does not respond
            // to the waiter's cancellation, so a cancelled wave
            // kept waiting for this cold load (~20 s) instead of
            // draining at once. Forward the cancel to the shared
            // load task: loadFresh's waitForInited then resumes
            // .cancelled at once and the load ends. A second
            // waiter (e.g. warm-up refresh) gets the same
            // .cancelled — refresh treats it as "not loaded this
            // time", the session stays missing, and the next
            // resolve retries, so no refcount is needed.
            return try await withTaskCancellationHandler {
                try await inFlight.value
            } onCancel: {
                inFlight.cancel()
            }
        }
        // The task inherits this actor's isolation, so `loadFresh`
        // (and its `queue.sync` waits) run off the main thread.
        let task = Task { [weak self] in
            guard let self else { throw SourceError.noChannels }
            return try await self.loadFresh(source: source, script: script)
        }
        loadingTasks[source.id] = task
        do {
            // (1.0.73) Same forwarding as the in-flight branch
            // above: without it a cancelled wave waited for the
            // whole load (see the comment there).
            let declared = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            loadingTasks.removeValue(forKey: source.id)
            return declared
        } catch {
            loadingTasks.removeValue(forKey: source.id)
            throw error
        }
    }

    /// The actual load, run once per source id (see `load`):
    /// build the session, evaluate prelude + script, wait for its
    /// `inited`. A failure invalidates the session and removes it,
    /// so the next call starts fresh.
    private func loadFresh(source: LXSource, script: String) async throws -> [LXSourceKey: [LXQuality]] {
        let session = JSCSourceSession(
            sourceID: source.id, script: script, info: source.info, httpSession: httpSession)
        guard session.preludeOK else {
            session.invalidate()
            throw SourceError.invalidResponse("LX source: host API failed to load")
        }
        sessions[source.id] = session
        // `lx.currentScriptInfo` (with the exact script text — some
        // scripts MD5 it) goes in before the script evaluates.
        let infoJSON = scriptInfoJSON(source: source, script: script)
        session.evaluate("lx.currentScriptInfo = \(infoJSON);", async: false)
        session.evaluate(script, async: true)
        do {
            let payload = try await waitForInited(session: session)
            let declared = Self.declaredSources(from: payload)
            session.setDeclared(declared)
            return declared
        } catch {
            session.invalidate()
            sessions.removeValue(forKey: source.id)
            throw error
        }
    }

    /// Ask a loaded source for an audio address. The script gets
    /// `{source, quality, musicInfo}`; the answer must be an
    /// http(s) URL string, at most 2048 characters, or the lookup
    /// fails with `.noResource` (the resolver moves on to the next
    /// source). A script's own error text is never surfaced — it
    /// may contain its API addresses or keys.
    func musicUrl(
        source: LXSource,
        key: LXSourceKey,
        quality: LXQuality,
        musicInfo: [String: Any]
    ) async throws -> String {
        // A missing session is reloaded on demand instead of
        // failing with `.noChannels`: a source can lose its
        // session (a failed load at startup, dropped after an
        // update) while its routes are still listed. The load
        // runs BEFORE the lookup clock below starts — inside the
        // 7.5 s window it would eat the lookup's budget and the
        // first call for a cold source would always time out.
        // The load itself is bounded by `loadTimeout`.
        try await ensureLoaded(source: source)
        guard let session = sessions[source.id], !session.invalid else {
            throw SourceError.noChannels
        }
        let payload: [String: Any] = [
            "source": key.rawValue,
            "quality": quality.rawValue,
            "musicInfo": musicInfo,
        ]
        let answer: String? = try await withTimeout(seconds: Self.lookupTimeout) { resume in
            let box = WeakSessionBox(session)
            let callback: @convention(block) (JSValue?, JSValue?) -> Void = { err, result in
                guard let session = box.session, !session.invalid else { return }
                if let err, !err.isNull, !err.isUndefined {
                    resume(.failure(SourceError.noResource))
                    return
                }
                resume(.success(result?.toString()))
            }
            session.queue.async {
                guard let session = box.session else { return }
                guard let fn = session.context.objectForKeyedSubscript("__lxMusicUrl"),
                      !fn.isUndefined else {
                    // The driver is missing (prelude or script
                    // broke): fail now instead of waiting out the
                    // 7.5 s lookup timeout.
                    resume(.failure(SourceError.noResource))
                    return
                }
                fn.call(withArguments: [payload, callback])
            }
        }
        guard let url = answer, url.count <= 2048, playableURL(url) != nil else {
            throw SourceError.noResource
        }
        return url
    }

    /// Make sure a live session exists for a source, loading its
    /// script on demand through `scriptLoader`. Throws
    /// `.noChannels` when there is no loader, the script is gone
    /// or disabled, or the load fails — the resolver then moves
    /// on to the next route.
    private func ensureLoaded(source: LXSource) async throws {
        if let session = sessions[source.id], !session.invalid {
            return
        }
        guard let loader = loaderBox.take(),
              let (fresh, script) = await loader(source.id) else {
            throw SourceError.noChannels
        }
        do {
            _ = try await load(source: fresh, script: script)
        } catch {
            throw SourceError.noChannels
        }
    }

    /// Drop a source's session (after an update, a delete, or a
    /// timeout — the next call starts it fresh).
    func drop(sourceID: String) {
        sessions[sourceID]?.invalidate()
        sessions.removeValue(forKey: sourceID)
    }

    // MARK: Private

    private func waitForInited(session: JSCSourceSession) async throws -> [String: Any] {
        try await withTimeout(seconds: Self.loadTimeout) { resume in
            session.setInitedResume(resume)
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
    /// first call wins, later calls (a late script answer, the
    /// timeout firing after success) are ignored.
    ///
    /// Cancellation (1.0.70): the wait also ends when the task is
    /// cancelled — the resume fires `.cancelled` at once instead
    /// of waiting for the timeout. Without this, a cancelled wave
    /// (1.0.68's first-wins `cancelAll`) waited for the script's
    /// own timeout (7.5 s lookup / 20 s load) before the group
    /// could exit, so every song waited for the slowest route.
    /// The timeout task keeps sleeping after a cancel, but its
    /// resume is a no-op by then.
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

    private func scriptInfoJSON(source: LXSource, script: String) -> String {
        let info: [String: Any] = [
            "name": source.info.name,
            "version": source.info.version,
            "author": source.info.author,
            "homepage": source.info.homepage,
            "description": source.info.description,
            "rawScript": script,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: info),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    /// The sources a script declared in its `inited` payload:
    /// `{key: {type: 'music', actions: [...], qualitys: [...]}}`.
    /// Only `music` entries with a `musicUrl` action count. A key
    /// with no `qualitys` list is treated as declaring all four
    /// tiers (the LX Music default).
    static func declaredSources(from inited: [String: Any]) -> [LXSourceKey: [LXQuality]] {
        guard let sources = inited["sources"] as? [String: Any] else { return [:] }
        var out: [LXSourceKey: [LXQuality]] = [:]
        for (keyString, entryValue) in sources {
            guard let key = LXSourceKey(rawValue: keyString),
                  let entry = entryValue as? [String: Any],
                  entry["type"] as? String == "music" else { continue }
            let actions = entry["actions"] as? [String] ?? []
            guard actions.contains("musicUrl") else { continue }
            let declared = (entry["qualitys"] as? [String] ?? []).compactMap { LXQuality(rawValue: $0) }
            out[key] = declared.isEmpty ? Array(LXQuality.allCases) : declared
        }
        return out
    }
}
