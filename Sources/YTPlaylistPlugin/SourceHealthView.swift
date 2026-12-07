import SwiftUI
import GnoixPluginKit

// MARK: - Source health (Yingxia `MusicSourceHealth`, UI half)
//
// One row per catalog platform, per channel, and per enabled
// extension: a status dot (green = answered last time, red =
// failed, amber = cooling down after repeated failures, gray =
// never checked), the last check time, and a "Probe all" button
// that searches each catalog for the probe query and resolves
// the first hit through each of its channels. A channel that
// needs a key the user never entered (HYW) is skipped, not
// marked down.
//
// Health is recorded in two places: this probe (explicit, from
// settings) and the player (implicit - every resolve records its
// channel's outcome, see PlayerViewModel). Both write the same
// persisted store (`source-health.json`), so a restart does not
// forget a channel was just failing.

@MainActor
final class SourceHealthViewModel: ObservableObject {
    enum Status {
        case unknown
        case ok
        case down
        case cooling
    }

    struct Row: Identifiable {
        var id: String
        var title: String
        var detail: String
        var status: Status
    }

    @Published private(set) var rows: [Row] = []
    @Published private(set) var isProbing = false

    private let health: SourceHealthStore
    private let subscription: CloudMusicSubscription
    private let settingsStore: PluginSettingsStore
    private let extSources: ExtLibraryStore?
    private let languageCode: String

    init(
        health: SourceHealthStore,
        subscription: CloudMusicSubscription,
        settingsStore: PluginSettingsStore,
        extSources: ExtLibraryStore? = nil
    ) {
        self.health = health
        self.subscription = subscription
        self.settingsStore = settingsStore
        self.extSources = extSources
        self.languageCode = LanguageManager.isCurrentlyEnglish() ? "en" : "zh-Hans"
    }

    /// Rebuild the rows from the persisted health records.
    func reload() async {
        let health = await health.load()
        var rows: [Row] = []
        for platform in [MusicPlatform.qq, .netease, .kuwo, .migu] {
            let record = health.records["catalog:\(platform.rawValue)"] ?? SourceHealthRecord()
            rows.append(Row(
                id: "catalog:\(platform.rawValue)",
                title: L.platformName(platform),
                detail: detail(for: record),
                status: status(for: record)
            ))
        }
        for channel in subscription.listing.channels {
            let record = health.records["channel:\(channel.id)"] ?? SourceHealthRecord()
            let needsKey = channel.id == "hyw" && settingsStore.settings.hywKey.isEmpty
            rows.append(Row(
                id: "channel:\(channel.id)",
                title: channel.displayName(languageCode: languageCode),
                detail: needsKey ? L.string("health.needsKey") : detail(for: record),
                status: needsKey ? .unknown : status(for: record)
            ))
        }
        for ext in extSources?.extensions ?? [] where ext.enabled && !ext.platforms.isEmpty {
            let record = health.records["ext:\(ext.id)"] ?? SourceHealthRecord()
            rows.append(Row(
                id: "ext:\(ext.id)",
                title: ext.name,
                detail: detail(for: record),
                status: status(for: record)
            ))
        }
        self.rows = rows
    }

    /// Probe everything: each catalog platform (search the probe
    /// query, then each of its channels with the first hit), and
    /// each enabled extension (search the probe query).
    func probeAll() async {
        isProbing = true
        defer { isProbing = false }
        let settings = settingsStore.settings
        await withTaskGroup(of: Void.self) { group in
            for platform in [MusicPlatform.qq, .netease, .kuwo, .migu] {
                group.addTask { await self.probePlatform(platform, settings: settings) }
            }
            for ext in extSources?.extensions ?? [] where ext.enabled && !ext.platforms.isEmpty {
                group.addTask { await self.probeExtension(ext) }
            }
        }
        await reload()
    }

    // MARK: Private

    private func status(for record: SourceHealthRecord) -> Status {
        guard let lastOK = record.lastOK else { return .unknown }
        if lastOK { return .ok }
        if let until = record.cooldownUntil, until > Date() { return .cooling }
        return .down
    }

    private func detail(for record: SourceHealthRecord) -> String {
        let label: String
        switch status(for: record) {
        case .unknown: label = L.string("health.unknown")
        case .ok: label = L.string("health.ok")
        case .down: label = L.string("health.down")
        case .cooling: label = L.string("health.cooling")
        }
        guard let checked = record.lastChecked else { return label }
        return label + " · " + checked.formatted(date: .omitted, time: .shortened)
    }

    private func catalog(for platform: MusicPlatform) -> any MusicCatalogSource {
        switch platform {
        case .qq: return QQMusicCatalog()
        case .netease: return NeteaseMusicCatalog()
        case .kuwo: return KuwoMusicCatalog()
        case .migu: return MiguMusicCatalog()
        case .ext: return QQMusicCatalog()
        }
    }

    /// One platform: search the probe query (records the catalog),
    /// then resolve the first hit through each of its channels
    /// (records each channel). The song ID comes from the live
    /// search - never from a hardcoded ID.
    private func probePlatform(_ platform: MusicPlatform, settings: PluginSettings) async {
        let catalog = catalog(for: platform)
        do {
            let tracks = try await catalog.search(SourceHealthProbe.probeQuery, page: 1)
            let ok = !tracks.isEmpty
            try? await health.recordProbe("catalog:\(platform.rawValue)", ok: ok)
            guard ok, let hit = tracks.first, let songID = hit.songID(for: platform) else { return }
            let providers = ChannelProviders.build(listing: subscription.listing)
            for provider in providers where provider.platforms.contains(platform) {
                if provider.id == "hyw" && settings.hywKey.isEmpty { continue }
                let result = await SourceHealthProbe.probeChannel(
                    provider, songID: songID, platform: platform,
                    quality: .standard, key: settings.hywKey)
                try? await health.recordProbe("channel:\(provider.id)", ok: result.ok)
            }
        } catch {
            try? await health.recordProbe("catalog:\(platform.rawValue)", ok: false)
        }
    }

    private func probeExtension(_ ext: MusicExtension) async {
        guard let catalog = extSources?.catalogs().first(where: { ($0 as? ExtCatalog)?.ext.id == ext.id }) else { return }
        let result = await SourceHealthProbe.probeCatalog(catalog)
        try? await health.recordProbe("ext:\(ext.id)", ok: result.ok)
    }
}

struct SourceHealthSection: View {
    @StateObject private var viewModel: SourceHealthViewModel

    init(
        health: SourceHealthStore,
        subscription: CloudMusicSubscription,
        settingsStore: PluginSettingsStore,
        extSources: ExtLibraryStore? = nil
    ) {
        _viewModel = StateObject(wrappedValue: SourceHealthViewModel(
            health: health, subscription: subscription,
            settingsStore: settingsStore, extSources: extSources))
    }

    var body: some View {
        Section {
            ForEach(viewModel.rows) { row in
                HStack(spacing: 12) {
                    Circle()
                        .fill(statusColor(row.status))
                        .frame(width: 10, height: 10)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.title)
                            .font(.subheadline)
                        Text(row.detail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }
            Button {
                Task { await viewModel.probeAll() }
            } label: {
                if viewModel.isProbing {
                    ProgressView(L.string("health.probing"))
                } else {
                    Text(L.string("health.probeAll"))
                }
            }
            .disabled(viewModel.isProbing)
        } header: {
            Text(L.string("health.title"))
        } footer: {
            Text(L.string("health.footer"))
        }
        .task {
            await viewModel.reload()
        }
    }

    private func statusColor(_ status: SourceHealthViewModel.Status) -> Color {
        switch status {
        case .unknown: return .gray
        case .ok: return .green
        case .down: return .red
        case .cooling: return .orange
        }
    }
}
