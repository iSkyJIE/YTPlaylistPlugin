#if DEBUG
import SwiftUI

// MARK: - QA for the listener's own servers and folders (Yingxia `MusicOwnQA.swift`, HEAD 1e1ac37)
//
// QA for the listener's own servers and folders, for screenshots on throwaway simulators and isolated runs:
// `-qaMusicServer "http://127.0.0.1:4590|user|password"` adds that server at launch (once);
// `-qaMusicLocalFolder <path>` adds a folder by path (iOS simulator);
// `-qaMusicOwnPage server|local|serverArtist|localArtist` opens that page on the home page;
// `-qaMusicOwnSection <section>` picks the list a server or local page opens on;
// `-qaMusicOwnQuery <text>` searches there; `-qaMusicOwnPlay 1` plays the first song listed;
// `-qaMusicServerEditor 1` opens the first server's editor in Music Settings (with `-qaMusicSettings 1`).
//
// Aloha adaptations:
// - Yingxia's `destination()` reads its `Store` from the environment; Aloha's pages take the shared
//   `AlohaViewModel` as a parameter, so it takes `viewModel` here.
// - `setUp()` and `destination(viewModel:)` are called from the module/home (outside this file): `setUp()`
//   once at launch, `destination(viewModel:)` where the home page mounts its QA page. Neither call site is
//   wired in this change — see the 1.0.100 report.
// - Failures go to `MusicDiagnostics`, as Yingxia's go to `Diagnostics`.
// - The macOS-only `qaIsolatedData` branch of Yingxia's `syncStars` is not ported: this plugin builds for
//   iOS only.
@MainActor enum MusicOwnQA {
    private static var didSetUp = false
    static var defaults: UserDefaults { .standard }

    static func setUp() async {
        guard !didSetUp else { return }
        didSetUp = true
        // QA's Keychain is kept in memory: a server saved by an earlier run has lost its password, and signs in again.
        let saved = MusicServerLibrary.shared.servers.first
        if let spec = defaults.string(forKey: "qaMusicServer"), saved.map({ MusicServerLibrary.shared.client($0.id) == nil }) ?? true {
            let parts = spec.components(separatedBy: "|")
            if parts.count == 3 {
                do {
                    try await MusicServerLibrary.shared.save(saved ?? MusicServer(name: "", address: parts[0], username: parts[1]), password: parts[2])
                } catch {
                    MusicDiagnostics.shared.record(.warning, "music", "qa server: \(error)")
                }
            }
        }
        if let path = defaults.string(forKey: "qaMusicLocalFolder"), MusicLocalLibrary.isAvailable,
           !MusicLocalLibrary.shared.folders.contains(where: { $0.path == URL(fileURLWithPath: path).standardizedFileURL.path }) {
            try? MusicOwnModel.shared.addFolder(URL(fileURLWithPath: path, isDirectory: true))
        }
    }

    static var page: String? { defaults.string(forKey: "qaMusicOwnPage") }
    static var section: String? { defaults.string(forKey: "qaMusicOwnSection") }
    static var query: String? { defaults.string(forKey: "qaMusicOwnQuery") }
    static var plays: Bool { defaults.bool(forKey: "qaMusicOwnPlay") }
    static var opensEditor: Bool { defaults.bool(forKey: "qaMusicServerEditor") }

    @ViewBuilder static func destination(viewModel: AlohaViewModel) -> some View {
        switch page {
        case "server":
            if let server = MusicServerLibrary.shared.servers.first { MusicServerView(serverID: server.id, viewModel: viewModel) }
        case "serverArtist":
            if let server = MusicServerLibrary.shared.servers.first {
                MusicServerArtistView(serverID: server.id, artistID: nil, name: defaults.string(forKey: "qaMusicOwnArtist") ?? "Test Tone Ensemble", viewModel: viewModel)
            }
        case "local": MusicLocalView(viewModel: viewModel)
        case "localArtist": MusicLocalArtistView(name: defaults.string(forKey: "qaMusicOwnArtist") ?? "Tone Band", viewModel: viewModel)
        default: EmptyView()
        }
    }
}
#endif
