import Foundation
import GnoixPluginKit

// MARK: - Plugin entry point
//
// The host finds this class with `NSClassFromString(manifest.entryClass)`
// and calls `register()`. The class name must match `manifest.json`
// `entryClass` ("YTPlaylistPluginEntry") exactly, and the registered module
// id must match `manifest.json` `id` ("ytplaylist") — the loader verifies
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
    }
}
