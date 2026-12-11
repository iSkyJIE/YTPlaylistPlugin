import SwiftUI
import UniformTypeIdentifiers

// MARK: - Music servers and local folders in Settings
//
// (Yingxia `MusicOwnSettings.swift`, 65b207d; settings tail order
// `MusicPlayerViews.swift:716-719`: LX sources → extensions →
// servers → local folders, the local section last.)
//
// Aloha adaptations:
// - Yingxia's `MusicSheet` is Aloha's plain `NavigationStack` +
//   inline title + Done button (the `LyricsSheetView` shape,
//   `LyricsView.swift:392-414`).
// - Yingxia's `Brand.amber` failure text is Aloha's
//   `ThemeRegions.standardDecor[3]` (the amber the empty-state
//   helper already uses, `FavoritesView.swift:417+`).
// - `MusicServerQuality.name` is the core's English name
//   (`MusicServers.swift:134-143` — the core has no localization,
//   the same pattern as `MusicPlatform.displayName`); the picker
//   shows it as-is. Wave 4 owns the .strings files, not this.
// - The sections take the shared `MusicOwnModel` as a parameter
//   (threaded from `AlohaModule.sharedStores`, the way the LX /
//   Ext stores reach `SettingsView`), instead of reading the
//   singleton directly — the model itself is still the one shared
//   instance, created once in the module.

/// The server being added or edited in Settings, and signing in
/// to it. (Yingxia `MusicServerDraft`, `MusicOwnSettings.swift:7-68`,
/// 65b207d.)
@MainActor @Observable final class MusicServerDraft {
    var name = ""
    var address = ""
    var username = ""
    var password = ""
    var quality = MusicServerQuality.original
    var cellularQuality = MusicServerQuality.original
    private(set) var busy = false
    var message: String?
    /// The server edited; nil while adding one.
    let editing: MusicServer?

    init(_ server: MusicServer? = nil) {
        editing = server
        if let server {
            name = server.name; address = server.address; username = server.username
            quality = server.quality; cellularQuality = server.cellularQuality
        }
    }

    var canSave: Bool {
        !busy && MusicServer.normalized(address: address) != nil && !username.trimmingCharacters(in: .whitespaces).isEmpty
            && (editing != nil || !password.isEmpty)
    }

    /// Signs in and saves; true when it worked. An edit that
    /// changes only the name or qualities saves without asking.
    /// (Yingxia `MusicOwnSettings.swift:31-48`, 65b207d — the
    /// sign-in is `MusicServerLibrary.save`, which saves nothing
    /// on failure.)
    func save() async -> Bool {
        var server = editing ?? MusicServer(address: address, username: username)
        server.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        server.quality = quality; server.cellularQuality = cellularQuality
        let address = MusicServer.normalized(address: self.address) ?? self.address
        if let editing, editing.address == address, editing.username == username.trimmingCharacters(in: .whitespaces), password.isEmpty {
            MusicServerLibrary.shared.update(server)
            return true
        }
        server.address = address; server.username = username
        busy = true; message = nil
        defer { busy = false }
        do {
            try await MusicServerLibrary.shared.save(server, password: password.isEmpty ? nil : password)
            password = ""
            return true
        } catch {
            message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return false
        }
    }

    static var note: String {
        L.string("own.serverNote")
    }
    static var cellularNote: String {
        L.string("own.cellularNote")
    }
}

/// Music Servers in Settings: each server opens its editor; Add
/// Server opens an empty one. (Yingxia `MusicServersSection`,
/// `MusicOwnSettings.swift:90-120`, 65b207d.)
struct MusicServersSection: View {
    let own: MusicOwnModel
    /// Threaded explicitly so the editor sheet paints the
    /// theme (1.0.128; the environment value did not reach it).
    let settingsStore: PluginSettingsStore
    @State private var editing: MusicServerDraft?

    var body: some View {
        Section {
            ForEach(own.servers) { server in
                Button { editing = MusicServerDraft(server) } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(server.displayName).foregroundStyle(.primary)
                            Text([server.summary, server.username].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("music.settings.server.\(server.id)")
            }
            // The sheet hangs off this one row: a Form spreads a
            // Section's modifiers over every row in it, so a sheet
            // on the Section is presented by every row at once and
            // dismisses itself (Yingxia `MusicServersSection`,
            // `MusicOwnSettings.swift:110-116`, HEAD 903fe33;
            // Jack 2026-12-10 saw Add Server flash and vanish).
            Button(L.string("own.addServer")) { editing = MusicServerDraft() }
                .accessibilityIdentifier("music.settings.addServer")
                .id("music.settings.addServer")
                .sheet(item: $editing) { MusicServerEditor(draft: $0, settingsStore: settingsStore) }
                #if DEBUG
                .task {
                    // After Music Settings has come up, and the QA server is in (the home's own task adds it).
                    // (Yingxia `MusicServersSection`, `MusicOwnSettings.swift:118-122`, HEAD 1e1ac37.)
                    guard MusicOwnQA.opensEditor else { return }
                    try? await Task.sleep(for: .seconds(2))
                    editing = MusicServerDraft(own.servers.first)
                }
                #endif
        } header: {
            Text(L.string("own.serversTitle"))
        } footer: {
            Text(MusicServerDraft.note)
        }
        .settingsGlassRows(store: settingsStore, glow: true)
    }
}

extension MusicServerDraft: Identifiable {
    nonisolated var id: ObjectIdentifier { ObjectIdentifier(self) }
}

/// Adding or editing a server: its address, account and stream
/// qualities. (Yingxia `MusicServerEditor`,
/// `MusicOwnSettings.swift:135-205`, 65b207d.)
struct MusicServerEditor: View {
    @Bindable var draft: MusicServerDraft
    @ObservedObject var settingsStore: PluginSettingsStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Group {
                Section {
                    field(L.string("own.serverAddress"), text: $draft.address, prompt: "http://192.168.1.2:4533", url: true)
                    field(L.string("own.username"), text: $draft.username, prompt: "")
                    SecureField(L.string("own.password"), text: $draft.password,
                                prompt: Text(draft.editing == nil ? L.string("own.passwordRequired") : L.string("own.passwordUnchanged")))
                        .accessibilityIdentifier("music.server.password")
                    field(L.string("own.serverName"), text: $draft.name,
                          prompt: MusicServer.normalized(address: draft.address).flatMap { URL(string: $0)?.host } ?? "")
                } footer: {
                    if let message = draft.message {
                        Text(message).foregroundStyle(ThemeRegions.standardDecor[3])
                    } else {
                        Text(MusicServerDraft.note)
                    }
                }
                Section {
                    Picker(L.string("own.streamQuality"), selection: $draft.quality) {
                        ForEach(MusicServerQuality.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                    Picker(L.string("own.cellularQuality"), selection: $draft.cellularQuality) {
                        ForEach(MusicServerQuality.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                } footer: {
                    Text(MusicServerDraft.cellularNote)
                }
                Section {
                    Button {
                        Task { if await draft.save() { dismiss() } }
                    } label: {
                        HStack {
                            Text(draft.editing == nil ? L.string("own.connect") : L.string("own.save"))
                            if draft.busy { Spacer(); ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(!draft.canSave)
                    .accessibilityIdentifier("music.server.save")
                    if let server = draft.editing {
                        Button(L.string("own.removeServer"), role: .destructive) {
                            MusicServerLibrary.shared.remove(server.id)
                            dismiss()
                        }
                    }
                }
                }
                .settingsGlassRows(store: settingsStore)
            }
            // (1.0.118) Glass cards on the theme canvas (theme
            // arrives in the environment from Settings).
            .settingsGlassPage(store: settingsStore)
            .navigationTitle(draft.editing == nil ? L.string("own.addServerTitle") : draft.editing?.displayName ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L.string("settings.done")) { dismiss() }
                        .foregroundStyle(settingsStore.settings.themePalette.accent)
                }
            }
        }
    }

    private func field(_ title: String, text: Binding<String>, prompt: String, url: Bool = false) -> some View {
        TextField(title, text: text, prompt: prompt.isEmpty ? nil : Text(prompt))
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never).keyboardType(url ? .URL : .default)
    }
}

/// Local Music in Settings: the folders indexed, Add Folder and
/// Rescan. (Yingxia `MusicLocalFoldersSection`,
/// `MusicOwnSettings.swift:208-252`, 65b207d.)
struct MusicLocalFoldersSection: View {
    let own: MusicOwnModel
    let settingsStore: PluginSettingsStore
    @State private var picking = false
    @State private var failure: String?

    var body: some View {
        Section {
            // (1.0.111) How many local songs there are in all, at
            // the top of the section (Jack 2026-12-10: the row was
            // missing). Yingxia's settings section has no total
            // row (`MusicOwnSettings.swift:210-256`, HEAD 903fe33)
            // — its count wording is the home row's / local page
            // header's (`MusicOwnViews.swift:161-163`,
            // `MusicLocalViews.swift:90`): indexing progress while
            // scanning, else the song count, singular included.
            // The count is the shared model's `localSongs`, kept
            // current by its refresh/scan paths; no new store.
            HStack {
                Text(L.string("music.platform.local"))
                Spacer(minLength: 8)
                Text(own.scan.map { String(format: L.string("own.indexing"), $0.found) }
                     ?? (own.localSongs == 1 ? L.string("home.tracksCount.singular")
                         : String(format: L.string("home.tracksCount"), own.localSongs)))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .accessibilityIdentifier("music.settings.localCount")
            ForEach(own.folders) { folder in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(folder.name)
                        Text(String(format: L.string("home.tracksCount"), folder.songs)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if !folder.isDocuments {
                        Button(role: .destructive) { own.removeFolder(folder.id) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(String(format: L.string("own.removeFolder"), folder.name))
                    }
                }
            }
            // The importer hangs off this one row, as the server
            // sheet hangs off Add Server: a Form spreads a
            // Section's modifiers over every row in it (Yingxia
            // `MusicLocalFoldersSection`,
            // `MusicOwnSettings.swift:228-239`, HEAD 903fe33).
            Button(L.string("own.addFolder")) { picking = true }
                .accessibilityIdentifier("music.settings.addFolder")
                .id("music.settings.addFolder")
                .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
                    switch result {
                    case .success(let url):
                        do { try own.addFolder(url); failure = nil } catch { failure = error.localizedDescription }
                    case .failure(let error): failure = error.localizedDescription
                    }
                }
            HStack {
                Button(L.string("own.rescan")) { Task { await own.scanLocal(force: true) } }.disabled(own.scan != nil)
                if let scan = own.scan {
                    Spacer()
                    Text(String(format: L.string("own.indexing"), scan.found)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            if let failure { Text(failure).font(.caption).foregroundStyle(ThemeRegions.standardDecor[3]) }
        } header: {
            Text(L.string("music.platform.local"))
        } footer: {
            Text(MusicLocalView.emptyMessage)
        }
        .settingsGlassRows(store: settingsStore, glow: true)
    }
}
