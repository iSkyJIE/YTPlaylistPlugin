import Foundation

// MARK: - Source budgets (Yingxia `MusicHealth.budgets`)
//
// Per-service request budgets inside a rolling window, counted
// before sending so a burst cannot overshoot. GD Studio allows 50
// requests per 5 minutes, Xinghai 30; a service with no limit here
// is unlimited. Pure value type, covered by tests. (Phase 3 adds
// cooling + persistence; Phase 1 only needs budgets.)

public struct SourceBudget: Sendable {
    private var requests: [String: [Date]] = [:]
    public static let window: TimeInterval = 5 * 60

    public init() {}

    /// Take one request from a service's budget, or throw
    /// `rateLimited` with when the oldest request in the window
    /// leaves it.
    public mutating func admit(service: String, limit: Int, now: Date = Date()) throws {
        var recent = (requests[service] ?? []).filter { now.timeIntervalSince($0) < Self.window }
        guard recent.count < limit else {
            requests[service] = recent
            throw SourceError.rateLimited(until: recent.min()?.addingTimeInterval(Self.window))
        }
        recent.append(now)
        requests[service] = recent
    }

    /// Requests left in a service's window, for diagnostics.
    public func remaining(service: String, limit: Int, now: Date = Date()) -> Int {
        limit - (requests[service] ?? []).filter { now.timeIntervalSince($0) < Self.window }.count
    }
}

// MARK: - Resolve attempts (Channels sheet)

/// One channel's outcome for one track: what the resolver asked
/// and what came back. Yingxia's `MusicChannelsView`
/// (`MusicPlayerViews.swift:468-528`) shows one row per
/// candidate — playable + format label, failed + error, or not
/// tried yet — and tapping a row switches to that channel
/// (`music.choose(candidate)`).
public struct ResolveAttempt: Sendable, Equatable {
    public var provider: String
    public var platform: MusicPlatform
    public var songID: String
    public enum Outcome: Sendable, Equatable {
        /// Answered with a playable address; `format` is the
        /// provider's quality claim (`"999"`, `"flac"`, ...).
        case succeeded(format: String?)
        /// Answered with an error.
        case failed(SourceError)
        /// The resolver never asked it (an earlier route won).
        case notTried
    }
    public var outcome: Outcome

    public init(provider: String, platform: MusicPlatform, songID: String, outcome: Outcome) {
        self.provider = provider
        self.platform = platform
        self.songID = songID
        self.outcome = outcome
    }
}

// MARK: - Source resolver (Yingxia `MusicResolver.select`, adapted)
//
// Walks the subscription's route order for a track's platform IDs
// and returns the first playable stream. Skips disabled channels,
// channels that don't cover the route's platform, and routes the
// track has no ID for. A channel's failure never stops the chain —
// the next route is tried until the list is exhausted or the overall
// deadline (15 s, Yingxia's resolver budget) passes.
//
// Phase 4 behaviour (Yingxia's resolver, adapted):
//   - One parallel wave (1.0.68): every usable route is asked at
//     once; the first answer wins and the rest are cancelled
//     (Jack 2026-12-09 08:41 HST, "parallel, fastest wins").
//     The old first-4 + serial rest starved the tail: a cold LX
//     route (~30 s) in the first wave held it open while the
//     serial rest ran out of the 15 s budget, so lx3…lx16 were
//     never asked. Subscription order is unchanged (channels
//     first, LX after): it still decides the candidate list and
//     which error is reported when all fail, just not who gets
//     asked.
//     (1.0.85) The winner is order-gated, not arrival-gated:
//     a later route's success is held for `priorityGrace` (1 s)
//     while an earlier route is still unanswered, so a fast bad
//     answer from a low-priority source cannot beat a good
//     channel that is a fraction of a second behind it. The
//     grace only applies to that case — the earliest route
//     winning first, a single route, and all-earlier-failed all
//     return at once. Priority is the position in the wave's
//     candidate list (subscription order, with a Channels-sheet
//     preferred provider moved first). Jack's "parallel,
//     fastest wins" still holds within one priority: routes of
//     the same standing race freely, and every route still
//     starts at t=0.
//   - Stream verification: when a `verifier` is set (the Range
//     prober), a resolved address is sniffed before it is returned;
//     a positively-bad address counts as `.noResource` and the
//     chain moves on.
//   - Cross-platform companion: when every route for the track's
//     own IDs fails, the catalogs for the platforms the track has
//     NO id for are searched for the same recording
//     (`MusicMatching.sameRecording`) and the IDs found are merged
//     across catalogs — a QQ-only song can still play through a
//     NetEase channel when its NetEase twin is found. The lookup
//     runs beside the own channels (see `select`): it starts after
//     `companionLookupDelay`, is capped at `companionLookupTimeout`,
//     and is cancelled when the own channels answer — looked for
//     only after they had all failed, there was no time left when
//     they failed by timing out, and every song of a QQ Music or
//     NetEase album was skipped in turn (Yingxia #2505).
//
// The resolver is an actor because it owns the mutable budget; all
// of its state is Sendable, so it can be used from any task.

/// What a resolve returns: the stream to play or download, and
/// the route that won it as a download candidate — Yingxia
/// `MusicResolver.select` returns a selection carrying both
/// (`MusicDownloads.resolve` records `selection.candidate` +
/// `selection.probe`, `MusicDownloads.swift:247`). Playback uses
/// the stream and ignores the candidate; the download path
/// records it on the queue item so the finisher can store it
/// with the song (1.0.90).
public struct ResolvedSource: Sendable {
    public let stream: ResolvedSourceStream
    public let candidate: DownloadCandidate

    public init(stream: ResolvedSourceStream, candidate: DownloadCandidate) {
        self.stream = stream
        self.candidate = candidate
    }
}

public actor SourceResolver {
    /// Overall budget for one selection, as in Yingxia.
    public static let selectionTimeout: TimeInterval = 15
    /// How long the song's own channels have before the other
    /// catalogs are searched for it: most answer well within it,
    /// and a search for every song played or prepared is more than
    /// the catalogs allow (Yingxia `MusicResolver.lookupDelay`,
    /// `MusicResolution.swift:288-292`, #2662).
    public static let companionLookupDelay: TimeInterval = 2.5
    /// The companion lookup's own cap (Yingxia
    /// `MusicResolution.swift:395`: `min(6, deadline - 1.5)`).
    public static let companionLookupTimeout: TimeInterval = 6
    /// How long a later route's success is held while an
    /// earlier-priority route is still unanswered (1.0.85):
    /// 1 s. Subscription channels answer in ~0.05–0.5 s when
    /// healthy (the 1.0.70/1.0.73 tests pin a 0.05 s fast win),
    /// so a good earlier channel almost always answers inside
    /// the grace; the price is at most one grace of added delay,
    /// and only in the held case — the earliest route winning
    /// first, a single route, and all-earlier-routes-failed all
    /// return at once with no added delay. The value is a
    /// latency bet, not a protocol constant: 1 s is ~2–20x the
    /// healthy channel latency, so it catches the good channel
    /// that is a fraction of a second behind a fast bad answer
    /// without ever approaching the 15 s budget.
    public static let priorityGrace: TimeInterval = 1.0
    /// This selection's overall budget. Defaults to
    /// `selectionTimeout` (15 s, Yingxia's resolver budget);
    /// injectable so tests can pin the deadline without waiting
    /// out the real budget (1.0.68).
    private let timeout: TimeInterval

    private let providers: [String: any MusicStreamProvider]
    private let order: [MusicRoutes.Route]
    private let budgets: [String: Int]
    private var budget = SourceBudget()
    /// Catalogs for the companion lookup (empty = no companion).
    private let catalogs: [any MusicCatalogSource]
    /// Optional stream verifier (the Range prober). Nil = trust
    /// the provider's answer as-is. A non-nil result is the veto
    /// error the resolver throws for that route (`.noResource`
    /// for a dead address, `.rateLimited` for a 429 — the latter
    /// counts against the channel's health).
    private let verifier: (@Sendable (URL, [String: String]) async -> SourceError?)?
    /// Health store the resolver records each route's outcome in
    /// (nil = no recording). Only counting failures (see
    /// `SourceError.countsAgainstChannel`) raise a channel's
    /// failure streak - a song a channel simply lacks never does.
    private let health: SourceHealthStore?

    /// The last selection's candidates with their outcomes (the
    /// Channels sheet's rows): set when a selection starts
    /// (every usable route as `.notTried`), updated by every
    /// `resolveOne` as it answers. Companion routes append.
    private var lastAttempts: [ResolveAttempt] = []

    public init(
        providers: [any MusicStreamProvider],
        order: [MusicRoutes.Route],
        budgets: [String: Int] = [:],
        catalogs: [any MusicCatalogSource] = [],
        verifier: (@Sendable (URL, [String: String]) async -> SourceError?)? = nil,
        health: SourceHealthStore? = nil,
        // Default is Self.selectionTimeout (15 s); `Self` cannot
        // be referenced from a default argument expression.
        selectionTimeout: TimeInterval = 15
    ) {
        var byID: [String: any MusicStreamProvider] = [:]
        for provider in providers { byID[provider.id] = provider }
        self.providers = byID
        self.order = order
        self.budgets = budgets
        self.catalogs = catalogs
        self.verifier = verifier
        self.health = health
        self.timeout = selectionTimeout
    }

    /// The last selection's candidates with their outcomes, in
    /// subscription order (the Channels sheet's rows). Empty
    /// before the first selection.
    public func lastResolveAttempts() -> [ResolveAttempt] { lastAttempts }

    /// Record one route's outcome in `lastAttempts` (called by
    /// `resolveOne` for every attempt; a companion route that
    /// was not a candidate appends a row).
    private func recordAttempt(provider: String, platform: MusicPlatform, songID: String, outcome: ResolveAttempt.Outcome) {
        if let index = lastAttempts.firstIndex(where: { $0.provider == provider && $0.platform == platform && $0.songID == songID }) {
            lastAttempts[index].outcome = outcome
        } else {
            lastAttempts.append(ResolveAttempt(provider: provider, platform: platform, songID: songID, outcome: outcome))
        }
    }

    /// The health key for a provider id: channels are
    /// "channel:<id>", LX sources and extensions keep their own
    /// ids ("lx:<id>" / "ext:<id>").
    private static func healthKey(for providerID: String) -> String {
        if providerID.hasPrefix("lx:") || providerID.hasPrefix("ext:") { return providerID }
        return "channel:\(providerID)"
    }

    /// Resolve a track to a playable stream.
    ///
    /// - Parameters:
    ///   - trackIDs: the track's song IDs by platform (its
    ///     `catalogIDs` plus its primary platform ID).
    ///   - track: the track itself, when known. Providers that
    ///     need more than an ID (LX sources need the title and
    ///     artist for `musicInfo`) receive it; the default
    ///     `MusicStreamProvider` implementation ignores it. The
    ///     companion lookup also needs it.
    ///   - quality: the tier to ask for.
    ///   - key: the user-entered key for keyed channels (HYW).
    ///   - disabledProviders: channel ids the user switched off.
    ///   - requiresLossless: when true (the `losslessOnly` tier),
    ///     a channel that answers with lossy audio counts as
    ///     failed (`.noResource`) and the chain moves on; when
    ///     every route answers lossy, the last such error is
    ///     thrown. See `isLossless(_:)`.
    ///   - preferredProvider: when set (the Channels sheet's
    ///     "switch channel"), routes of that provider are asked
    ///     first — Yingxia `music.choose(candidate)`.
    /// - Returns: the first stream a channel answers with.
    /// - Throws: the last channel's error, `.noChannels` when no
    ///   route could even be attempted, or `.timeout` past the
    ///   deadline.
    public func select(
        trackIDs: [MusicPlatform: String],
        track: PlaylistTrack? = nil,
        quality: MusicAudioQuality,
        key: String,
        disabledProviders: Set<String> = [],
        requiresLossless: Bool = false,
        preferredProvider: String? = nil
    ) async throws -> ResolvedSource {
        let deadline = Date().addingTimeInterval(timeout)
        // Usable routes, in subscription order: a provider that
        // exists, covers the platform, has an ID for it, and is
        // not disabled. A usable route counts as attempted even
        // when the budget refuses it below (the error then is the
        // rate limit, not "no channels").
        var usable: [(route: MusicRoutes.Route, provider: any MusicStreamProvider, songID: String)] = []
        for route in order {
            guard !disabledProviders.contains(route.provider),
                  let provider = providers[route.provider],
                  provider.platforms.contains(route.platform),
                  let songID = trackIDs[route.platform] else { continue }
            usable.append((route, provider, songID))
        }
        guard !usable.isEmpty else { throw SourceError.noChannels }
        // A chosen channel goes first (the Channels sheet's
        // switch); the rest keep subscription order.
        if let preferredProvider {
            usable.sort { ($0.route.provider == preferredProvider) && ($1.route.provider != preferredProvider) }
        }
        // The Channels sheet's rows start as "not tried".
        lastAttempts = usable.map {
            ResolveAttempt(provider: $0.route.provider, platform: $0.route.platform, songID: $0.songID, outcome: .notTried)
        }
        var lastError: SourceError = .noResource

        // Companion lookup, Yingxia `MusicResolver.select`
        // (`MusicResolution.swift:383-400`): the other catalogs are
        // searched beside the own channels, starting after
        // `companionLookupDelay` (or at once when none is left to
        // ask — here the waves below are that "left to ask"), capped
        // at `min(6, deadline - 1.5)`, and cancelled when the own
        // channels answer. A search for every song is more than the
        // catalogs allow (#2662), so the task only searches after
        // the delay, and the delay is spent sleeping — cancelled
        // before it elapses when the own channels answer first.
        let companionTask: Task<[MusicPlatform: String]?, Never>? = {
            guard let track, !catalogs.isEmpty else { return nil }
            return Task {
                try? await Task.sleep(for: .seconds(Self.companionLookupDelay))
                guard !Task.isCancelled else { return nil }
                let timeout = max(0.5, min(Self.companionLookupTimeout, deadline.timeIntervalSinceNow - 1.5))
                guard timeout >= 0.5 else { return nil }
                return await withTaskGroup(of: [MusicPlatform: String]?.self) { group in
                    group.addTask { await self.companionIDs(for: track, deadline: deadline) }
                    group.addTask {
                        try? await Task.sleep(for: .seconds(timeout))
                        return nil
                    }
                    let first = await group.next() ?? nil
                    group.cancelAll()
                    return first
                }
            }
        }()
        defer { companionTask?.cancel() }

        // One parallel wave over every usable route (1.0.68):
        // subscription order still decides the candidate list
        // (channels first, LX after) and the deterministic last
        // error, but every route starts at once and the first
        // answer wins — Jack 2026-12-09 08:41 HST, "parallel,
        // fastest wins". The old first-4 + serial rest starved
        // the tail: a cold LX route in the first wave held it
        // open past the budget, and the serial rest then had no
        // time left for lx3…lx16. (1.0.85) "Wins" is order-gated
        // now, not arrival-gated: a later route's success is
        // held for `priorityGrace` (1 s) while an earlier route
        // is still unanswered — see `runParallelWave`. The wave
        // enforces the shared deadline itself (see
        // runParallelWave), so a slow route cannot eat the whole
        // 15 s either.
        do {
            return try await runParallelWave(usable, track: track, quality: quality, key: key, deadline: deadline, requiresLossless: requiresLossless)
        } catch let error as SourceError {
            // A cancelled selection stops here — it must not fall
            // through to the companion lookup.
            if error == .cancelled || Task.isCancelled { throw SourceError.cancelled }
            lastError = error
        } catch {
            if Task.isCancelled { throw SourceError.cancelled }
            lastError = .network(error.localizedDescription)
        }

        // Companion: the same recording on another platform, then
        // its routes. The lookup already ran beside the own
        // channels (above); only its result is awaited here, so a
        // slow own channel cannot starve it of the budget
        // (Yingxia #2505). Only runs when the track itself is known.
        if Date() <= deadline,
           let companionIDs = await companionTask?.value {
            var attemptedKeys = Set(usable.map { "\($0.route.provider)|\($0.route.platform.rawValue)" })
            for route in order {
                if Date() > deadline { throw SourceError.timeout }
                guard !disabledProviders.contains(route.provider),
                      let provider = providers[route.provider],
                      provider.platforms.contains(route.platform),
                      let songID = companionIDs[route.platform] else { continue }
                let key = "\(route.provider)|\(route.platform.rawValue)"
                guard !attemptedKeys.contains(key) else { continue }
                attemptedKeys.insert(key)
                do {
                    let stream = try await resolveOne((route, provider, songID), track: track, quality: quality, key: key, requiresLossless: requiresLossless)
                    return ResolvedSource(stream: stream, candidate: DownloadCandidate(platform: route.platform, songID: songID, provider: route.provider))
                } catch let error as SourceError {
                    lastError = error
                } catch {
                    lastError = .network(error.localizedDescription)
                }
            }
        }

        throw lastError
    }

    /// Whether a resolved stream is actually lossless, from what
    /// the provider claimed. The providers do not share one claim
    /// vocabulary — each names its tier its own way — so this
    /// recognises every lossless claim the six channels, LX
    /// sources and extensions produce:
    ///   - vkeys `kbps`: `"999"` (lossless) vs `"320"` / `"128"`;
    ///   - gdstudio `br`: `"br 999"` vs `"br 320"` / `"br 128"`;
    ///   - hyw / xinghai / nianxin / LX: `"flac"`, `"flac24bit"`,
    ///     `"lossless"` vs `"320k"`, `"128k"`, `"exhigh"`,
    ///     `"standard"`;
    ///   - migu tiers: `"SQ"` (lossless) vs `"HQ"` / `"PQ"`;
    ///   - extensions: the `MusicAudioQuality` raw value.
    /// A claim of `nil` or an unrecognised claim falls back to the
    /// URL's extension (`.flac` / `.wav` / `.alac` / `.aiff` count
    /// as lossless); anything else is not lossless. The check is
    /// deliberately strict: under `losslessOnly`, an answer whose
    /// quality cannot be established as lossless must not play.
    /// Pure, covered by tests.
    public static func isLossless(_ stream: ResolvedSourceStream) -> Bool {
        if let claimed = stream.claimedQuality {
            let text = claimed.lowercased().replacingOccurrences(of: " ", with: "")
            if text == "sq" { return true }
            let losslessMarkers = ["flac", "lossless", "999", "1411", "24bit", "hires", "hi-res", "alac"]
            if losslessMarkers.contains(where: { text.contains($0) }) { return true }
            let lossyMarkers = ["320", "128", "exhigh", "standard", "hq", "pq", "mp3", "aac", "ogg"]
            if lossyMarkers.contains(where: { text.contains($0) }) { return false }
            // A recognised shape with no marker above (e.g. an
            // extension's raw tier name) — fall through to the URL.
        }
        switch stream.url.pathExtension.lowercased() {
        case "flac", "wav", "alac", "aiff": return true
        default: return false
        }
    }

    /// One route: budget, provider, lossless gate, verifier.
    /// Throws the provider's error, `.rateLimited` when the budget
    /// refuses, `.noResource` when the verifier vetoes the address
    /// or (under `requiresLossless`) when the answer is lossy.
    /// The track is passed through (LX providers need it for
    /// `musicInfo`); the default provider overload ignores it.
    private func resolveOne(
        _ item: (route: MusicRoutes.Route, provider: any MusicStreamProvider, songID: String),
        track: PlaylistTrack?, quality: MusicAudioQuality, key: String, requiresLossless: Bool = false
    ) async throws -> ResolvedSourceStream {
        if let limit = budgets[item.route.provider] {
            do {
                try budget.admit(service: item.route.provider, limit: limit)
            } catch {
                recordAttempt(provider: item.route.provider, platform: item.route.platform, songID: item.songID, outcome: .failed(.rateLimited(until: nil)))
                throw SourceError.rateLimited(until: nil)
            }
        }
        do {
            let stream = try await item.provider.resolve(
                item.songID, platform: item.route.platform, track: track, quality: quality, key: key)
            if requiresLossless && !Self.isLossless(stream) {
                // The channel only had lossy audio: that route
                // fails, like a missing song. It is not the
                // channel's fault, so nothing is recorded against
                // its health — the next route is simply tried.
                recordAttempt(provider: item.route.provider, platform: item.route.platform, songID: item.songID, outcome: .failed(.noResource))
                throw SourceError.noResource
            }
            if let verifier, let veto = await verifier(stream.url, stream.headers) {
                // The channel answered garbage (or is rate
                // limiting): the veto error is what the caller
                // sees. A counting veto (429) is recorded against
                // the channel; a dead address is not the channel's
                // fault, so `.noResource` is not recorded.
                if veto.countsAgainstChannel {
                    try? await health?.recordFailure(
                        Self.healthKey(for: item.route.provider),
                        error: veto)
                }
                recordAttempt(provider: item.route.provider, platform: item.route.platform, songID: item.songID, outcome: .failed(veto))
                throw veto
            }
            try? await health?.recordSuccess(Self.healthKey(for: item.route.provider))
            recordAttempt(provider: item.route.provider, platform: item.route.platform, songID: item.songID, outcome: .succeeded(format: stream.claimedQuality))
            return stream
        } catch let error as SourceError {
            recordAttempt(provider: item.route.provider, platform: item.route.platform, songID: item.songID, outcome: .failed(error))
            if error.countsAgainstChannel {
                try? await health?.recordFailure(Self.healthKey(for: item.route.provider), error: error)
            }
            throw error
        } catch {
            // A task cancelled by the parallel wave's first win is
            // not a network failure — it simply never answered.
            if Task.isCancelled {
                recordAttempt(provider: item.route.provider, platform: item.route.platform, songID: item.songID, outcome: .failed(.cancelled))
                throw SourceError.cancelled
            }
            recordAttempt(provider: item.route.provider, platform: item.route.platform, songID: item.songID, outcome: .failed(.network(error.localizedDescription)))
            throw SourceError.network(error.localizedDescription)
        }
    }

    /// Run routes in parallel; the first success wins (the rest
    /// are cancelled). When all fail, the error is the LAST route
    /// in order's — not whichever happened to finish last — so the
    /// reported error is deterministic, the way the serial
    /// resolver's was. A timer task enforces the shared `deadline`
    /// (1.0.68): without it a slow route held the wave open past
    /// the budget. (1.0.85) The winner is order-gated, not
    /// arrival-gated: a later route's success is held for
    /// `priorityGrace` while an earlier route is still
    /// unanswered, so a fast bad answer from a low-priority
    /// source cannot beat a good channel that is a fraction of
    /// a second behind it. Within one priority — or when the
    /// earliest route answers first — nothing is held: the
    /// first success returns at once, exactly as before.
    private func runParallelWave(
        _ items: [(route: MusicRoutes.Route, provider: any MusicStreamProvider, songID: String)],
        track: PlaylistTrack?, quality: MusicAudioQuality, key: String, deadline: Date, requiresLossless: Bool = false
    ) async throws -> ResolvedSource {
        guard !items.isEmpty else { throw SourceError.noResource }
        // The deadline used to be received but never enforced: a
        // cold LX route (~30 s) held the wave open long past the
        // 15 s budget while the tail was never asked. A timer
        // task now fires at the deadline so the wave ends on time
        // (1.0.68).
        return try await withThrowingTaskGroup(of: (Int, Result<ResolvedSource, SourceError>).self) { group in
            for (index, item) in items.enumerated() {
                group.addTask {
                    do {
                        let stream = try await self.resolveOne(item, track: track, quality: quality, key: key, requiresLossless: requiresLossless)
                        return (index, .success(ResolvedSource(stream: stream, candidate: DownloadCandidate(platform: item.route.platform, songID: item.songID, provider: item.route.provider))))
                    } catch let error as SourceError {
                        return (index, .failure(error))
                    } catch {
                        if Task.isCancelled { return (index, .failure(.cancelled)) }
                        return (index, .failure(.network(error.localizedDescription)))
                    }
                }
            }
            group.addTask {
                let remaining = deadline.timeIntervalSinceNow
                if remaining > 0 { try? await Task.sleep(for: .seconds(remaining)) }
                if Task.isCancelled { return (-1, .failure(.cancelled)) }
                return (-1, .failure(.timeout))
            }
            var failures: [Int: SourceError] = [:]
            var unanswered = Set(items.indices)
            // (1.0.85) The held success: a later route answered
            // while an earlier route was still unanswered. It is
            // used as soon as every earlier route has failed, or
            // when the grace runs out — whichever comes first.
            // Only the earliest held success is kept: a later
            // success never displaces an earlier one.
            var held: (index: Int, resolved: ResolvedSource)?
            var graceTimerAdded = false
            for try await (index, result) in group {
                // Index -1 is the deadline timer: the budget ran
                // out with routes still unanswered. A held
                // success beats the timeout — the grace (1 s) is
                // far shorter than the budget (15 s), so this
                // only fires if the grace timer itself was lost.
                if index == -1 {
                    if let held {
                        group.cancelAll()
                        return held.resolved
                    }
                    if case .failure(let error) = result { throw error }
                    throw SourceError.timeout
                }
                // Index -2 is the priority-grace timer (1.0.85):
                // the grace ran out with earlier routes still
                // unanswered — use the held success.
                if index == -2 {
                    if let held {
                        group.cancelAll()
                        return held.resolved
                    }
                    continue
                }
                unanswered.remove(index)
                switch result {
                case .success(let resolved):
                    // No earlier route is still unanswered: this
                    // success wins at once — the common case
                    // (the earliest route answered first, or
                    // every earlier route already failed) pays
                    // no grace at all.
                    guard unanswered.contains(where: { $0 < index }) else {
                        group.cancelAll()
                        return resolved
                    }
                    // An earlier route is still unanswered: hold
                    // this success and give the earlier route a
                    // short grace to answer instead. A later
                    // success never displaces an earlier held
                    // one, and the grace clock starts at the
                    // first hold — it is not restarted by a
                    // second success.
                    switch held {
                    case .none:
                        held = (index, resolved)
                    case .some(let current) where index < current.index:
                        held = (index, resolved)
                    case .some:
                        break
                    }
                    if !graceTimerAdded {
                        graceTimerAdded = true
                        group.addTask {
                            try? await Task.sleep(for: .seconds(Self.priorityGrace))
                            if Task.isCancelled { return (-2, .failure(.cancelled)) }
                            return (-2, .failure(.timeout))
                        }
                    }
                case .failure(let error):
                    if error == .cancelled { throw SourceError.cancelled }
                    failures[index] = error
                    // Every earlier route has now failed: the
                    // held success is the best answer left —
                    // use it at once instead of waiting out the
                    // grace, so a later route is never starved
                    // by earlier failures.
                    if let held, !unanswered.contains(where: { $0 < held.index }) {
                        group.cancelAll()
                        return held.resolved
                    }
                    if unanswered.isEmpty {
                        // Every route answered: no reason to wait
                        // for the deadline timer — report the
                        // last route's error, as before.
                        throw failures[failures.keys.max() ?? 0] ?? .noResource
                    }
                }
            }
            if let held { return held.resolved }
            throw failures[failures.keys.max() ?? 0] ?? .noResource
        }
    }

    /// Find the same recording on another platform: search every
    /// catalog for "<title> <artist>", take the first
    /// `sameRecording` hit's IDs. The query is built from the
    /// track itself — no hardcoded song IDs anywhere.
    ///
    /// Yingxia `MusicCompanionFinder.find`
    /// (`MusicResolution.swift:748-771`): only the catalogs for
    /// platforms the track has NO id for are searched — the track's
    /// own catalog is never asked, so its own id can never come
    /// back as the "companion". Matches merge across catalogs
    /// (one catalog's twin adds NetEase, another's adds Kuwo) and
    /// the result only counts when it adds a platform
    /// (`wider.ids.count > track.ids.count`). The old code searched
    /// every catalog and returned the first hit's ids at once, so
    /// the home catalog usually answered first with the song
    /// itself and the twin on the other platforms was never tried.
    private func companionIDs(
        for track: PlaylistTrack, deadline: Date
    ) async -> [MusicPlatform: String]? {
        guard Date() <= deadline else { return nil }
        let missing = catalogs.filter { track.allSongIDs[$0.platform] == nil }
        guard !missing.isEmpty else { return nil }
        let query = [track.title, track.artist].compactMap { $0 }.joined(separator: " ")
        guard !query.isEmpty else { return nil }
        let found = await withTaskGroup(of: (Int, [PlaylistTrack]).self) { group in
            for (index, catalog) in missing.enumerated() {
                group.addTask { (index, (try? await catalog.search(query, page: 1)) ?? []) }
            }
            var found: [Int: [PlaylistTrack]] = [:]
            for await (index, list) in group { found[index] = list }
            return found
        }
        var merged = track.allSongIDs
        for index in missing.indices {
            guard let list = found[index],
                  let match = list.first(where: { MusicMatching.sameRecording($0, track) }) else { continue }
            for (platform, id) in match.allSongIDs where merged[platform] == nil {
                merged[platform] = id
            }
        }
        return merged.count > track.allSongIDs.count ? merged : nil
    }
}
