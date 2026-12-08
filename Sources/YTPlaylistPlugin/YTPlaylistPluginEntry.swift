import Foundation
import GnoixPluginKit

// MARK: - Plugin entry point
//
// The host finds this class with `NSClassFromString(manifest.entryClass)`
// and calls `register()`. The class name must match `manifest.json`
// `entryClass` ("YTPlaylistPluginEntry") exactly, and the registered module
// id must match `manifest.json` `id` ("aloha") — the loader verifies
// the module appears in `ModuleRegistry.shared.sortedModules` under that
// id, otherwise the load is reported as failed.

/// @objc name is the contract: it is what `manifest.json` points at.
@objc(YTPlaylistPluginEntry)
@MainActor
public final class YTPlaylistPluginEntry: NSObject, GnoixPluginEntryPoint {

    public static func register() {
        ModuleRegistry.shared.register(RegisteredModule(
            descriptor: YTPlaylistModule.descriptor,
            capabilities: YTPlaylistModule.capabilities,
            makeModule: { YTPlaylistModule() }
        ))
        // Eager Now Playing registration (1.0.19): the host
        // mounts the full-player presenter on its FIRST body
        // evaluation, and Gnoix loads all plugins in
        // `SceneDelegate` before the window appears — so the
        // module must already be the registered provider by
        // then. Registering in `makeRootView` (1.0.12–1.0.14)
        // was too late: the presenter branch had already
        // evaluated, the presenter was never mounted when the
        // bar was first tappable, and the host bar later
        // appeared next to the in-tab bar. Instantiating here
        // is safe: the module init is empty, and
        // `prepareHostNowPlaying` only registers the provider
        // (and the settings entry) — it does NOT build a view
        // model, because there is no context at load; the
        // shared view model is created later by the first
        // `makeRootView` (see YTPlaylistModule). The host bar
        // itself is off by design in 1.0.20 (the track subject
        // stays false — 1.0.19's host bar never appeared on
        // device); the registration stays because the
        // host-root presenter mount needs it.
        if let module = ModuleRegistry.shared.instance(for: "aloha") as? YTPlaylistModule {
            module.prepareHostNowPlaying()
        }
    }
}
