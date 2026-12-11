import Foundation

// MARK: - Extension LX bridge (Yingxia `MusicExtensionLX`, adapted)
//
// Answers an extension's `ext.lx.request('musicUrl', data, options)`
// through an LX Music source the listener imported. Yingxia
// (`Sources/TVCore/MusicExtensions.swift:411-441`, HEAD 1e1ac37):
// only the `musicUrl` event, enabled sources in turn, each asked
// at the tier it declares (the requested tier when it has it, else
// the lossless fallback), the first answer wins, the last failure
// is what the extension hears when every source fails.
//
// ADAPTATION — the sync contract: Yingxia's bridge is async and
// its session answers the script by calling it again (`call()`,
// `MusicExtensions.swift:302-340`, at most 2 LX answers per call).
// Aloha's extensions are synchronous (`ext._search` /
// `ext._getUrl` return values directly), so the bridge is reached
// through the synchronous `__hostLxSync` host function
// (`ExtSession.lxSync`, 10 s semaphore wait — the same bound as
// the existing `__hostHttpSync` bridge) and the value comes back
// in the same evaluation instead of a re-call. The ask itself is
// unchanged: enabled sources in turn, lossless fallback, first
// answer wins.

/// Answers an extension's LX Music request through the listener's
/// imported LX sources.
final class ExtLXBridge: @unchecked Sendable {
    private weak var lxSources: LXSourceLibraryStore?

    init(lxSources: LXSourceLibraryStore) {
        self.lxSources = lxSources
    }

    /// Ask the enabled LX sources in turn for an audio address.
    /// Returns the URL string of the first source that answers.
    /// Throws the last source's failure when every source fails,
    /// or a plain reason when there is nothing to ask (no sources,
    /// no source for the catalog, no such event).
    func request(event: String, data: [String: Any], options: [String: Any]) async throws -> String {
        guard event == "musicUrl" else {
            throw SourceError.unsupportedFormat("This extension asks an LX Music source for something Aloha doesn't support.")
        }
        guard let store = lxSources else {
            throw SourceError.noChannels
        }
        let enabled = await store.sources.filter(\.enabled)
        guard !enabled.isEmpty else {
            throw SourceError.noChannels
        }
        // Which catalog: the caller's `options.source` first, else
        // the musicInfo's own source (Yingxia
        // `MusicExtensionLX.request`).
        let keyString = (options["source"] as? String)
            ?? ((data["musicInfo"] as? [String: Any])?["source"] as? String)
            ?? ""
        guard let key = LXSourceKey(rawValue: keyString) else {
            throw SourceError.noResource
        }
        let sources = enabled.filter { $0.sources[key.rawValue] != nil }
        guard !sources.isEmpty else {
            throw SourceError.noResource
        }
        let musicInfo = data["musicInfo"] as? [String: Any] ?? [:]
        var failure: Error = SourceError.noResource
        for source in sources {
            try Task.checkCancellation()
            let declared = source.declaredQualities(for: key)
            // The requested tier when the source declares it, else
            // the lossless fallback (Yingxia
            // `LXSourceKey.quality(from:declared:for:.lossless)`),
            // else 320k.
            let quality: LXQuality
            if let type = data["type"] as? String,
               let asked = LXQuality(rawValue: type), declared.contains(asked) {
                quality = asked
            } else if let fallback = LXSourceInfo.qualityFor(requested: .lossless, declared: declared) {
                quality = fallback
            } else {
                quality = .q320k
            }
            do {
                return try await store.lxMusicURL(source: source, key: key, quality: quality, musicInfo: musicInfo)
            } catch {
                failure = error
            }
        }
        throw failure
    }
}
