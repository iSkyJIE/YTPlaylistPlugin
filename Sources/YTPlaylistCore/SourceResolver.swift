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

// MARK: - Source resolver (Yingxia `MusicResolver.select`, simplified)
//
// Walks the subscription's route order for a track's platform IDs
// and returns the first playable stream. Skips disabled channels,
// channels that don't cover the route's platform, and routes the
// track has no ID for. A channel's failure never stops the chain —
// the next route is tried until the list is exhausted or the overall
// deadline (15 s, Yingxia's resolver budget) passes. Cross-platform
// companion lookup, parallel waves, probing and prefetch are Phase 3.
//
// The resolver is an actor because it owns the mutable budget; all
// of its state is Sendable, so it can be used from any task.

public actor SourceResolver {
    /// Overall budget for one selection, as in Yingxia.
    public static let selectionTimeout: TimeInterval = 15

    private let providers: [String: any MusicStreamProvider]
    private let order: [MusicRoutes.Route]
    private let budgets: [String: Int]
    private var budget = SourceBudget()

    public init(
        providers: [any MusicStreamProvider],
        order: [MusicRoutes.Route],
        budgets: [String: Int] = [:]
    ) {
        var byID: [String: any MusicStreamProvider] = [:]
        for provider in providers { byID[provider.id] = provider }
        self.providers = byID
        self.order = order
        self.budgets = budgets
    }

    /// Resolve a track to a playable stream.
    ///
    /// - Parameters:
    ///   - trackIDs: the track's song IDs by platform (its
    ///     `catalogIDs` plus its primary platform ID).
    ///   - track: the track itself, when known. Providers that
    ///     need more than an ID (LX sources need the title and
    ///     artist for `musicInfo`) receive it; the default
    ///     `MusicStreamProvider` implementation ignores it.
    ///   - quality: the tier to ask for.
    ///   - key: the user-entered key for keyed channels (HYW).
    ///   - disabledProviders: channel ids the user switched off.
    /// - Returns: the first stream a channel answers with.
    /// - Throws: the last channel's error, `.noChannels` when no
    ///   route could even be attempted, or `.timeout` past the
    ///   deadline.
    public func select(
        trackIDs: [MusicPlatform: String],
        track: PlaylistTrack? = nil,
        quality: MusicAudioQuality,
        key: String,
        disabledProviders: Set<String> = []
    ) async throws -> ResolvedSourceStream {
        let deadline = Date().addingTimeInterval(Self.selectionTimeout)
        var attempted = false
        var lastError: SourceError = .noResource
        for route in order {
            if Date() > deadline { throw SourceError.timeout }
            guard !disabledProviders.contains(route.provider) else { continue }
            guard let provider = providers[route.provider],
                  provider.platforms.contains(route.platform),
                  let songID = trackIDs[route.platform] else { continue }
            // The route is usable: it counts as attempted even when
            // the budget refuses it below (the error then is the
            // rate limit, not "no channels").
            attempted = true
            if let limit = budgets[route.provider] {
                do {
                    try budget.admit(service: route.provider, limit: limit)
                } catch {
                    lastError = .rateLimited(until: nil)
                    continue
                }
            }
            do {
                return try await provider.resolve(songID, platform: route.platform, track: track, quality: quality, key: key)
            } catch let error as SourceError {
                lastError = error
            } catch {
                lastError = .network(error.localizedDescription)
            }
        }
        if !attempted { throw SourceError.noChannels }
        throw lastError
    }
}
