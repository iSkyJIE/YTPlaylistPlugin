import SwiftUI
import GnoixPluginKit

// MARK: - YouTube Playlist module
//
// Implements the host `GnoixModule` contract and nothing else. All
// services come from the injected `GnoixModuleContext` (preferences,
// theme, storage, network, logger); this module uses no host singletons
// directly and does not import any other module.
//
// The module is a native SwiftUI interface (no web view): paste any
// public YouTube playlist link, see its tracks, save it into My
// Playlists, and play the tracks one after another with AVPlayer.
// Playback UI is hosted by the module itself — a Gnoix module CAN host
// its own player UI: its root view is a SwiftUI view like any other
// module (the YT-DLP template hosts its resolve/download UI the same
// way), and AVPlayer is a plain iOS framework. No host player surface
// is needed for audio-only playback.

@MainActor
public final class YTPlaylistModule: GnoixModule {

    public static let descriptor = GnoixModuleDescriptor(
        id: "ytplaylist",
        title: "YouTube 歌单",
        iconSystemName: "music.note.list",
        order: 10,
        version: "1.0.3"
    )

    /// No large cache is needed: playlists are small JSON (track
    /// metadata only — audio URLs are never stored) and audio streams
    /// straight from the network at play time.
    public static let capabilities: Set<GnoixCapability> = []

    /// Last context handed to a view, kept only for lifecycle logging.
    private var lastContext: GnoixModuleContext?

    public init() {}

    public func makeRootView(context: GnoixModuleContext) -> AnyView {
        lastContext = context
        return AnyView(YTPlaylistRootView(context: context))
    }

    /// No native settings view in 1.0.0: there is nothing to configure
    /// (no quality picker — audio plays HLS-first, itag 140 only as
    /// a fallback; no account, no matching source to pick).
    public func makeSettingsView(context: GnoixModuleContext) -> AnyView? {
        nil
    }

    public func moduleDidActivate() {
        lastContext?.logger.log("YouTube Playlist module activated", level: .info, tag: "YTPlaylistPlugin")
    }

    public func moduleDidDeactivate() {
        lastContext?.logger.log("YouTube Playlist module deactivated", level: .info, tag: "YTPlaylistPlugin")
    }

    public func moduleWillUnload() {
        lastContext?.logger.log("YouTube Playlist module unloading", level: .info, tag: "YTPlaylistPlugin")
        lastContext = nil
    }
}
