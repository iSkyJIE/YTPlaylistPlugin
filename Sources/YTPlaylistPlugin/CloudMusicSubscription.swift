import Foundation
import Combine
import GnoixPluginKit

// MARK: - CloudMusic subscription (Yingxia `MusicCloudChannels`, adapted)
//
// The channel list + resolution order come from Yingxia's public
// subscription file. At runtime the plugin fetches it when the
// network is up and caches the raw JSON in the plugin's data
// directory; when offline (or when the fetch fails) it falls back
// to the cached copy, then to the bundled snapshot in the core
// (`CloudMusicListing.bundled`). The bundled snapshot is what
// keeps playback working when the subscription file is ever
// unreachable — it is a snapshot, not a live dependency.
//
// This is a dependency, stated honestly: if Yingxia's public
// subscription file goes away, the plugin still plays from the
// bundled snapshot, but new channels / order changes stop arriving
// until the file is back. The channels themselves are third-party
// services and can change or rate-limit independently of us.

@MainActor
final class CloudMusicSubscription: ObservableObject {
    static let cacheFileName = "tvbox-music.json"

    @Published private(set) var listing: CloudMusicListing = CloudMusicListing.bundled
    @Published private(set) var lastRefresh: Date?

    private let dataDirectory: URL
    private let network: any GnoixNetworkMonitoring
    private let session: URLSession

    init(context: GnoixModuleContext) {
        self.dataDirectory = context.storage.dataDirectory
        self.network = context.network
        self.session = URLSession(configuration: .ephemeral)
        loadCache()
    }

    /// Test / preview entry point: no host context.
    init(dataDirectory: URL) {
        self.dataDirectory = dataDirectory
        self.network = OfflineNetwork()
        self.session = URLSession(configuration: .ephemeral)
        loadCache()
    }

    private final class OfflineNetwork: GnoixNetworkMonitoring {
        var isConnected: Bool { false }
        var isWiFi: Bool { false }
    }

    // MARK: Cache

    private var cacheURL: URL { dataDirectory.appendingPathComponent(Self.cacheFileName) }

    private func loadCache() {
        guard let data = try? Data(contentsOf: cacheURL),
              let listing = try? CloudMusicListing.parse(data) else { return }
        self.listing = listing
    }

    // MARK: Refresh

    /// Fetch the subscription file when online. A successful fetch
    /// replaces the listing and rewrites the cache; any failure
    /// leaves the current listing (cached or bundled) in place.
    func refresh() async {
        guard network.isConnected else { return }
        var request = URLRequest(url: CloudMusicListing.subscriptionURL)
        request.timeoutInterval = 10
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let listing = try? CloudMusicListing.parse(data) else { return }
            self.listing = listing
            self.lastRefresh = Date()
            try? FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
            try? data.write(to: cacheURL, options: .atomic)
        } catch {
            return
        }
    }

    // MARK: Build

    /// The resolver for the current listing + settings: providers
    /// built from the listing, the subscription order, and the
    /// per-channel budgets. Called when the listing or the settings
    /// change; the player keeps the resolver it was given until
    /// then (cheap to rebuild, but rebuilding mid-track would
    /// reset the budget counters).
    ///
    /// `extraProviders` / `extraOrder` append fallback routes
    /// after the subscription order — LX sources (Phase 2) and
    /// extensions (Phase 4) are asked only when the channels fail.
    /// `catalogs` feeds the resolver's cross-platform companion
    /// lookup; `verifyStreams` turns on the Range prober (Phase 4).
    func makeResolver(
        settings: PluginSettings,
        extraProviders: [any MusicStreamProvider] = [],
        extraOrder: [MusicRoutes.Route] = [],
        catalogs: [any MusicCatalogSource] = [],
        verifyStreams: Bool = true,
        health: SourceHealthStore? = nil
    ) -> SourceResolver {
        let providers = ChannelProviders.build(listing: listing, session: session) + extraProviders
        var budgets: [String: Int] = [:]
        for channel in listing.channels {
            if let budget = channel.budget { budgets[channel.id] = budget }
        }
        // LX sources share ONE `lx` budget: 60 lookups per 5
        // minutes across all of them (Yingxia
        // `MusicSourceHealth.budgets["lx"] = 60`, admitted as
        // `admit("lx")` at `MusicLXSources.swift:425`). The old
        // code set 60 per source id — the mis-cited "60 lookups
        // per 5 minutes per source" — so sixteen sources could
        // spend 960 lookups in a window. (Per-route health is
        // already recorded centrally by the resolver for every
        // route, LX included.)
        if extraProviders.contains(where: { $0.id.hasPrefix("lx:") }) {
            budgets["lx"] = 60
        }
        // The ternary form does not type-check here: the compiler
        // cannot infer the closure's parameter types through the
        // `? : nil` unification, so build it in an if/else with
        // the closure's types written out.
        let verifier: (@Sendable (URL, [String: String]) async -> SourceError?)?
        if verifyStreams {
            verifier = { (url: URL, headers: [String: String]) async -> SourceError? in
                await MusicProber.probe(url, headers: headers)
            }
        } else {
            verifier = nil
        }
        // The detailed prober: format, duration and completeness
        // read from the file itself, with the AVFoundation
        // inspector for the headers the sniff cannot settle (MP4).
        // The legacy `verifier` veto stays as the fallback for
        // resolvers built without a prober; when the prober is
        // set the veto never runs. (1.0.104) The closure is typed
        // as a local first: a closure literal in a ternary with
        // nil on the other side has no type to infer from, so the
        // compiler calls the expression ambiguous.
        let probeClosure: MusicStreamProbe = { stream, expected in
            try await MusicProber.probeStream(stream, expected: expected, inspector: MusicProbeInspector.inspect)
        }
        let prober: MusicStreamProbe? = verifyStreams ? probeClosure : nil
        return SourceResolver(
            providers: providers,
            order: listing.routes.order + extraOrder,
            budgets: budgets,
            catalogs: catalogs,
            verifier: verifier,
            health: health,
            routes: listing.routes,
            prober: prober
        )
    }
}
