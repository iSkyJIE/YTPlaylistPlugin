import SwiftUI
import UIKit

// MARK: - Import Playlist (Yingxia `MusicPlaylistImportView.swift`, c7e2eba)
//
// A playlist link from another music app, or a pasted list of
// songs, is read, matched by name against the app's catalogs,
// reviewed, then saved as one of the listener's own playlists
// (Yingxia header comment, `MusicPlaylistImportView.swift:3-6`).
// The page is `MusicPlaylistImportView` (`:9`); its title is
// "Import Playlist" (`:27`). Phases idle -> reading -> matching
// -> finished, plus failed(String); the body switches on the
// phase (`:39-48`); the saved state replaces everything once
// saved (`:333-356`).
//
// Aloha adaptations:
// - The engine is Wave 2C's `MusicPlaylistImportSession`
//   (`MusicPlaylistMatching.swift`): the page only drives it
//   (`start`, `cancel`, `tracksToSave`, `choose`, `setIncluded`,
//   `includeUnsure`) and never re-implements matching.
// - Yingxia's `MusicLayout.art` is 48pt here (see `GlassKit`
//   `SectionGlyph`: "Yingxia `MusicLayout.art`
//   (MusicView.swift:339)"); the header cover is art * 1.75
//   (`:208-247` -> 84pt) and the saved-state art is art * 2
//   (`:333-356` -> 96pt). Row spacing is 2, as every other
//   Aloha page ported from Yingxia (`MusicCollectionView`).
// - Yingxia's `controlButton` / `Chip` / `StatusNotice` /
//   `EmptyResults` / `RouteLink` / `MusicArtwork` / `MusicTime`
//   have no Aloha counterparts: buttons use `GlassButtonStyle`
//   (prominent ones pass the theme accent explicitly, 1.0.52),
//   chips use `GlassChipStyle`, notices copy the search page's
//   notice shape, empty states use the shared `emptyState`,
//   navigation uses `NavigationLink` / `.navigationDestination`
//   (the Button + destination pattern, 1.0.47), covers use
//   `CachedCoverImage`, durations use `formatTrackDuration`
//   (Yingxia `MusicTime.text`).
// - No iOS toolbar entry: Yingxia has none either (the home
//   toolbar entry is tvOS only, `MusicView.swift:424-436`).
// - No QA code (`MusicImportQADemo`, `-qaImportText`,
//   `-qaImportDemo` — plan §4) and no deep link
//   (`yingxia://music/import` — not portable by a Gnoix
//   plugin, plan §7).
// - Cover (1.0.99, G2): Yingxia's save downloads the source
//   cover and stores it as the playlist's artwork
//   (`MusicPlaylistArtwork.prepare` / `.save`,
//   `MusicPlaylistImportView.swift:314-332`), and the saved
//   state shows it through `PlaylistArtwork`. Rows draw it the
//   same way (`PlaylistShelfCard`, `MyPlaylistsView`,
//   `TrackListView`); without a stored cover they fall back to
//   the first track's `coverURL`, as before.
// - Save: the imported list is OWNED, not live. It is built
//   as a `SavedPlaylist` with `sourceInput` = the pasted text,
//   `declaredTotalCount` = the source's total, `isComplete`
//   per the read (`unread == 0`), and the `local-imported-`
//   id prefix — the same prefix `createPlaylist` relies on
//   for lists with no upstream, so the sync guards in
//   `AlohaViewModel` (`autoSyncIfNeeded`, `syncPlaylist`)
//   never re-fetch it. It is written with a `PlaylistStore`
//   over the view model's data directory (the same file
//   `AlohaViewModel`'s store writes) and the published list
//   is refreshed with `viewModel.reload()`.
// - Strings: new UI strings use `L.string` keys in the
//   existing style; the keys are listed in the Wave 3A report
//   for Wave 4 to add to both `.strings` files (this file
//   must not edit them).

/// The page: what to import, then the review
/// (Yingxia `MusicPlaylistImportView`, `:9`).
struct MusicPlaylistImportView: View {
    @ObservedObject var viewModel: AlohaViewModel
    var initialText = ""

    @State private var text = ""
    @State private var session = MusicPlaylistImportSession()
    @State private var filter: MusicImportMatchState?
    @State private var name = ""
    @State private var saving = false
    @State private var saved: SavedPlaylist?
    @State private var saveFailed = false
    @State private var started = false
    /// The saved list whose track list is open ("Open Playlist").
    @State private var openPlaylist: SavedPlaylist?

    // MARK: Aloha's own import (second, independent block)
    //
    // The same page also carries Aloha's own import: paste a
    // YouTube/Spotify link, read it directly, save it — no name
    // matching, no review. It reuses the own-import path
    // (`viewModel.addPlaylist()`) instead of duplicating fetch
    // logic, and keeps its own input, button, error and saved
    // state — it never touches the Yingxia session above.
    // (1.0.110) This block is the own-import's home now: the
    // home page's import row and sheet are gone (Jack
    // 2026-12-10 23:14 HST); the search suggestion still opens
    // its own copy of the form.
    @State private var ownText = ""
    @State private var ownErrorKey: String?
    @State private var ownSaved: SavedPlaylist?

    private var accent: Color { viewModel.player.themeAccent }
    private var amber: Color { viewModel.player.themeAmber }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if let saved {
                    savedState(saved)
                } else {
                    switch session.phase {
                    case .idle: input(failure: nil)
                    case .failed(let message): input(failure: message)
                    case .reading: reading
                    case .matching, .finished: review
                    }
                    ownImportBlock
                }
            }
            .padding(.horizontal, 16)
        }
        .background { ThemeBackdrop(settings: viewModel.settingsStore.settings) }
        .navigationTitle(L.string("music.import.title"))
        .navigationBarTitleDisplayMode(.inline)
        .alohaPlayerInset(player: viewModel.player, contentGap: 16)
        .navigationDestination(isPresented: Binding(
            get: { openPlaylist != nil },
            set: { if !$0 { openPlaylist = nil } }
        )) {
            if let playlist = openPlaylist {
                TrackListView(playlist: playlist, viewModel: viewModel)
            }
        }
        .task {
            guard !started else { return }
            started = true
            if !initialText.isEmpty {
                text = initialText
                start()
            }
        }
    }

    private func start() {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return }
        filter = nil
        name = ""
        saveFailed = false
        session.start(input)
    }

    // MARK: Input (`:109-163`)

    @ViewBuilder private func input(failure: String?) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L.string("music.import.prompt"))
                .font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 10) {
                TextField(
                    L.string("music.import.fieldLabel"), text: $text,
                    prompt: Text(L.string("music.import.fieldPlaceholder")), axis: .vertical
                )
                .lineLimit(4...10)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit(start)
                .accessibilityIdentifier("music.import.text")
                HStack {
                    detected
                    Spacer(minLength: 0)
                    if text.isEmpty {
                        // (1.0.97) Yingxia `input()`
                        // (`App/MusicPlaylistImportView.swift:131-133`,
                        // c7e2eba and HEAD 1e1ac37 — identical): the
                        // system PasteButton, not a hand-rolled
                        // pasteboard button. Yingxia's
                        // `.appControlSize` is its alias for
                        // `.controlSize`
                        // (`App/GlassKit.swift:352-354`), so
                        // `.controlSize(.small)` here is the same call.
                        PasteButton(payloadType: String.self) { strings in if let pasted = strings.first { text = pasted } }
                            .labelStyle(.titleAndIcon).buttonBorderShape(.capsule).controlSize(.small)
                    } else {
                        Button { text = "" } label: {
                            Label(L.string("home.clear"), systemImage: "xmark.circle")
                        }
                        .buttonStyle(.plain).font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(14)
            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(.primary.opacity(0.08), lineWidth: 1)
            }
            if let failure {
                notice(text: failure, symbol: "exclamationmark.triangle.fill", tint: amber)
            }
            Button(action: start) {
                ControlButtonLabel(
                    title: L.string("music.import.import"), systemImage: "square.and.arrow.down")
            }
            .buttonStyle(GlassButtonStyle(prominent: true, tint: accent))
            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("music.import.start")
            Text(L.string("music.import.footnote"))
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 16)
    }

    /// What the box holds, as it will be read: a playlist link
    /// and its app, or a number of songs (`:165-177`).
    @ViewBuilder private var detected: some View {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let link = MusicPlaylistLinks.find(in: trimmed) {
            Label(
                String(format: L.string("search.importSuggestion"), link.service.name),
                systemImage: "link"
            )
            .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
        } else if !trimmed.isEmpty, !MusicPlaylistLinks.hasLink(trimmed) {
            let count = MusicPlaylistText.songs(from: trimmed, limit: 10_000).count
            if count > 0 {
                Label(
                    String(format: L.string("home.tracksCount"), count),
                    systemImage: "list.bullet"
                )
                .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                .monospacedDigit()
            }
        }
    }

    // MARK: Reading (`:179-190`)

    private var reading: some View {
        VStack(spacing: 18) {
            ProgressView()
            Text(L.string("music.import.reading")).font(.headline)
            Button { session.cancel() } label: {
                Text(L.string("home.renameCancel")).padding(.horizontal, 8)
            }
            .buttonStyle(GlassButtonStyle())
        }
        .frame(maxWidth: .infinity).padding(.vertical, 60)
    }

    // MARK: Review (`:192-206`)

    @ViewBuilder private var review: some View {
        if let playlist = session.playlist {
            header(playlist).padding(.bottom, 16)
            if saveFailed {
                notice(
                    text: L.string("search.saveFailed"),
                    symbol: "exclamationmark.triangle.fill", tint: amber)
                .padding(.bottom, 12)
            }
            notices(playlist)
            progress.padding(.bottom, 12)
            chips.padding(.bottom, 8)
            let shown = session.items.filter { filter == nil || $0.match.state == filter }
            if shown.isEmpty, !session.isWorking {
                emptyState(
                    symbol: "music.note.list",
                    title: L.string("music.import.noSongsHere"),
                    message: nil,
                    settings: viewModel.settingsStore.settings
                )
            }
            ForEach(shown) { item in
                MusicImportRow(
                    item: item, session: session, matching: session.isWorking,
                    accent: accent, amber: amber)
            }
        }
    }

    /// Header (`:208-247`): cover at art * 1.75, editable name,
    /// summary, Save / Stop-or-Start-Over.
    private func header(_ playlist: MusicImportedPlaylist) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 14) {
                if let cover = playlist.cover {
                    CachedCoverImage(url: cover) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.secondary.opacity(0.2)
                    }
                    .frame(width: 84, height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                } else {
                    Image(systemName: "music.note.list")
                        .font(.title)
                        .foregroundStyle(.secondary)
                        .frame(width: 84, height: 84)
                        .background(Color.secondary.opacity(0.2))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                VStack(alignment: .leading, spacing: 6) {
                    TextField(
                        L.string("music.import.namePlaceholder"), text: $name,
                        prompt: Text(defaultName(playlist))
                    )
                    .font(.title3.weight(.semibold))
                    .textFieldStyle(.plain)
                    .accessibilityIdentifier("music.import.name")
                    Text(summary(playlist))
                        .font(.subheadline).foregroundStyle(.secondary)
                        .lineLimit(2).monospacedDigit()
                }
            }
            let count = session.tracksToSave.count
            HStack(spacing: 10) {
                Button { Task { await save(playlist) } } label: {
                    ControlButtonLabel(
                        title: String(format: L.string("music.import.saveSongs"), count),
                        systemImage: "checkmark")
                }
                .buttonStyle(GlassButtonStyle(prominent: true, tint: accent))
                .disabled(count == 0 || session.isWorking || saving)
                .accessibilityIdentifier("music.import.save")
                if session.isWorking {
                    Button { session.cancel() } label: {
                        ControlButtonLabel(
                            title: L.string("player.stop"), systemImage: "stop.fill")
                    }
                    .buttonStyle(GlassButtonStyle())
                } else {
                    Button {
                        session = MusicPlaylistImportSession()
                        filter = nil
                        name = ""
                    } label: {
                        ControlButtonLabel(
                            title: L.string("music.import.startOver"),
                            systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(GlassButtonStyle())
                }
                if saving { ProgressView() }
            }
            .lineLimit(1)
        }
        .onAppear { if name.isEmpty { name = playlist.name } }
    }

    private func defaultName(_ playlist: MusicImportedPlaylist) -> String {
        playlist.name.isEmpty ? L.string("music.import.defaultName") : playlist.name
    }

    /// "`Service` · `owner` · `N` songs" (`:253-258`).
    private func summary(_ playlist: MusicImportedPlaylist) -> String {
        var parts = [playlist.service.name]
        if let owner = playlist.owner, !owner.isEmpty { parts.append(owner) }
        parts.append(String(format: L.string("home.tracksCount"), playlist.songs.count))
        return parts.joined(separator: " · ")
    }

    /// Notices (`:260-276`).
    @ViewBuilder private func notices(_ playlist: MusicImportedPlaylist) -> some View {
        if playlist.service == .spotify, playlist.total == nil {
            notice(
                text: L.string("music.import.spotifyFirst100"),
                symbol: "info.circle.fill", tint: .secondary)
            .padding(.bottom, 12)
        } else if playlist.unread > 0 {
            let total = playlist.total ?? playlist.songs.count
            let limited = playlist.songs.count >= MusicPlaylistReader.songLimit
            notice(
                text: limited
                    ? String(
                        format: L.string("music.import.limited"),
                        total, playlist.songs.count)
                    : String(
                        format: L.string("music.import.partial"),
                        playlist.songs.count, total),
                symbol: "info.circle.fill", tint: .secondary)
            .padding(.bottom, 12)
        }
        if session.stopped {
            notice(
                text: L.string("music.import.stopped"),
                symbol: "pause.circle.fill", tint: .secondary)
            .padding(.bottom, 12)
        }
    }

    /// Progress (`:278-286`).
    @ViewBuilder private var progress: some View {
        if session.phase == .matching {
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(
                    value: Double(session.done),
                    total: Double(max(1, session.items.count)))
                Text(String(
                    format: L.string("music.import.matching"),
                    session.done, session.items.count))
                .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }

    /// Chips (`:288-312`): All / Matched / Unsure / Not Found
    /// plus the Include/Leave-Out-Unsure bulk chip.
    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button { filter = nil } label: {
                    Text(L.string("search.filter.version.all") + " \(session.items.count)")
                }
                .buttonStyle(GlassChipStyle(selected: filter == nil, tint: accent))
                ForEach(
                    [MusicImportMatchState.matched, .unsure, .notFound], id: \.self
                ) { state in
                    Button { filter = filter == state ? nil : state } label: {
                        HStack(spacing: 6) {
                            Image(systemName: MusicImportRow.symbol(state))
                            Text(MusicImportRow.name(state) + " \(session.count(state))")
                        }
                    }
                    .buttonStyle(GlassChipStyle(selected: filter == state, tint: accent))
                }
                let unsure = session.items.filter { $0.match.state == .unsure }
                if !unsure.isEmpty {
                    let allIn = unsure.allSatisfy(\.included)
                    Button { session.includeUnsure(!allIn) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: allIn ? "minus.circle" : "plus.circle")
                            Text(L.string(
                                allIn ? "music.import.leaveOutUnsure" : "music.import.includeUnsure"))
                        }
                    }
                    .buttonStyle(GlassChipStyle(selected: false, tint: accent))
                }
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: Saving (`:314-332`, adapted — see the file header)

    private func save(_ playlist: MusicImportedPlaylist) async {
        saving = true
        saveFailed = false
        defer { saving = false }
        // The source's cover, made small, as the list's own photo
        // (G2, Yingxia `MusicPlaylistImportView.save`,
        // `App/MusicPlaylistImportView.swift:314-332`, HEAD 1e1ac37):
        // 10 seconds, the browser's user agent, only when the
        // server answers well and the picture is under 8 MB.
        // When the cover cannot be fetched, the list is still
        // saved — it falls back to its first song's cover.
        var cover: Data?
        if let url = playlist.cover {
            cover = await Task.detached(priority: .userInitiated) { () -> Data? in
                var request = URLRequest(url: url, timeoutInterval: 10)
                request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
                guard let (data, response) = try? await URLSession.shared.data(for: request),
                      (response as? HTTPURLResponse)?.statusCode ?? 0 < 400, data.count < 8_000_000 else { return nil }
                return MusicPlaylistArtwork.prepare(data)
            }.value
        }
        let tracks = viewModel.dedupTracks(session.tracksToSave)
        // (1.0.99, G12) A blank name takes the source's name, numbered
        // when it is taken — Yingxia's save names its list through
        // `create`, which numbers a taken fallback (`unused`).
        var title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty { title = viewModel.unusedName(defaultName(playlist)) }
        let created = SavedPlaylist(
            playlistId: "local-imported-\(UUID().uuidString)",
            title: title,
            sourceInput: text.trimmingCharacters(in: .whitespacesAndNewlines),
            declaredTotalCount: playlist.total,
            isComplete: playlist.unread == 0,
            tracks: tracks,
            source: tracks.first?.source
        )
        do {
            let store = PlaylistStore(directory: viewModel.context.storage.dataDirectory)
            _ = try await store.add(created)
            if let cover {
                try? MusicPlaylistArtwork.save(cover, id: created.playlistId, directory: viewModel.context.storage.dataDirectory)
            }
            await viewModel.reload()
            saved = created
        } catch {
            saveFailed = true
        }
    }

    /// Saved state (`:333-356`).
    private func savedState(_ playlist: SavedPlaylist) -> some View {
        VStack(spacing: 18) {
            // (1.0.99, G2) Yingxia `MusicPlaylistImportView.savedState`
            // (`MusicPlaylistImportView.swift:333-336`): the list's own
            // photo at twice the row size, else its first song's cover.
            PlaylistArtwork(playlistId: playlist.playlistId, directory: viewModel.context.storage.dataDirectory, size: 96) {
                if let cover = playlist.tracks.first?.coverURL {
                    CachedCoverImage(url: cover) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.secondary.opacity(0.2)
                    }
                    .frame(width: 96, height: 96)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                } else {
                    Image(systemName: "music.note.list")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                        .frame(width: 96, height: 96)
                        .background(Color.secondary.opacity(0.2))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
            Text(L.string("music.import.saved")).font(.title3.weight(.semibold))
            Text(savedLine(playlist))
                .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            HStack(spacing: 12) {
                Button { openPlaylist = playlist } label: {
                    ControlButtonLabel(
                        title: L.string("music.import.openPlaylist"),
                        systemImage: "music.note.list")
                }
                .buttonStyle(GlassButtonStyle(prominent: true, tint: accent))
                Button {
                    saved = nil
                    text = ""
                    session = MusicPlaylistImportSession()
                    filter = nil
                    name = ""
                } label: {
                    ControlButtonLabel(
                        title: L.string("music.import.importAnother"),
                        systemImage: "plus")
                }
                .buttonStyle(GlassButtonStyle())
            }
            .fixedSize()
        }
        .frame(maxWidth: .infinity).padding(.vertical, 40)
    }

    /// "`“name” · N songs`", singular "1 song" (`:333-356`).
    private func savedLine(_ playlist: SavedPlaylist) -> String {
        playlist.tracks.count == 1
            ? String(format: L.string("music.import.savedOneSong"), playlist.displayTitle)
            : String(format: L.string("music.import.savedSongs"), playlist.displayTitle, playlist.tracks.count)
    }

    // MARK: Aloha's own import (second block)

    /// Aloha's own import, as a second independent block: its
    /// own title, input, button, state and output. The title and
    /// field reuse the sheet's keys (`home.importPlaylist`,
    /// `home.urlPlaceholder`, `home.importHint`); the Add button
    /// and its progress reuse `home.add` / `home.adding`. A
    /// success shows the saved list with an Open button; a
    /// failure shows the sheet's error key in amber.
    private var ownImportBlock: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider().padding(.vertical, 8)
            Text(L.string("home.importPlaylist")).font(.headline)
            TextField(L.string("home.urlPlaceholder"), text: $ownText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .textFieldStyle(.plain)
                .padding(14)
                .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(.primary.opacity(0.08), lineWidth: 1)
                }
            HStack {
                Spacer(minLength: 0)
                if ownText.isEmpty {
                    Button {
                        if let pasted = UIPasteboard.general.string {
                            ownText = pasted
                        }
                    } label: {
                        Label(L.string("home.paste"), systemImage: "doc.on.clipboard")
                    }
                    .buttonStyle(.plain).font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                } else {
                    Button { ownText = "" } label: {
                        Label(L.string("home.clear"), systemImage: "xmark.circle")
                    }
                    .buttonStyle(.plain).font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                }
            }
            Button { Task { await addOwn() } } label: {
                if viewModel.isAdding {
                    ProgressView(L.string("home.adding"))
                } else {
                    Text(L.string("home.add"))
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(GlassButtonStyle(prominent: true, tint: accent))
            .disabled(viewModel.isAdding || ownText.isEmpty)
            if let ownErrorKey {
                Label(L.string(ownErrorKey), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(amber)
            }
            if let ownSaved {
                HStack(spacing: 10) {
                    Text(savedLine(ownSaved))
                        .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                    Spacer(minLength: 8)
                    Button { openPlaylist = ownSaved } label: {
                        ControlButtonLabel(
                            title: L.string("music.import.openPlaylist"),
                            systemImage: "music.note.list")
                    }
                    .buttonStyle(GlassButtonStyle())
                }
            }
            Text(L.string("home.importHint"))
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 16)
    }

    /// The sheet's path: `viewModel.addPlaylist()` reads
    /// `viewModel.urlText` and saves through the same store.
    /// The newest saved list is the one just added
    /// (`PlaylistStore.add` inserts at the top).
    private func addOwn() async {
        ownErrorKey = nil
        ownSaved = nil
        viewModel.urlText = ownText.trimmingCharacters(in: .whitespacesAndNewlines)
        await viewModel.addPlaylist()
        if let errorKey = viewModel.errorKey {
            ownErrorKey = errorKey
        } else {
            ownSaved = viewModel.playlists.first
            ownText = ""
        }
    }

    // MARK: Notice

    /// Yingxia `StatusNotice` (`GlassKit.swift:1010`) in the
    /// search page's shape: icon + text, 14pt of tinted glass,
    /// 10pt below it.
    private func notice(text: String, symbol: String, tint: Color) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text).foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassSurface(.regular.tint(tint.opacity(0.12)), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.bottom, 10)
    }
}

/// One song of the review: the playlist's song, and the catalog
/// song picked for it. The row opens the other songs found; the
/// mark beside it puts the song in or leaves it out
/// (`MusicImportRow`, `:358-460`).
private struct MusicImportRow: View {
    let item: MusicPlaylistImportSession.Item
    let session: MusicPlaylistImportSession
    let matching: Bool
    let accent: Color
    let amber: Color

    static func name(_ state: MusicImportMatchState) -> String {
        switch state {
        case .pending: L.string("music.import.waiting")
        case .matched: L.string("music.import.matched")
        case .unsure: L.string("music.import.unsure")
        case .notFound: L.string("music.import.notFound")
        }
    }

    static func symbol(_ state: MusicImportMatchState) -> String {
        switch state {
        case .pending: "clock"
        case .matched: "checkmark.circle.fill"
        case .unsure: "questionmark.circle.fill"
        case .notFound: "xmark.circle"
        }
    }

    private var tint: Color {
        switch item.match.state {
        case .matched: .green
        case .unsure: amber
        case .pending, .notFound: .secondary
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            NavigationLink {
                MusicImportChoiceView(id: item.id, session: session, accent: accent)
            } label: {
                content
            }
            .buttonStyle(.plain)
            .disabled(item.match.state == .pending)
            if item.match.track != nil {
                Button { session.setIncluded(!item.included, for: item.id) } label: {
                    Image(systemName: item.included ? "checkmark.square.fill" : "square")
                        .font(.title3).foregroundStyle(item.included ? accent : .secondary)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L.string(item.included ? "music.import.leaveOut" : "music.import.include"))
            } else {
                Color.clear.frame(width: 44, height: 44)
            }
        }
    }

    private var content: some View {
        HStack(spacing: 14) {
            Group {
                if item.match.state == .pending {
                    if matching {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: Self.symbol(.pending))
                    }
                } else {
                    Image(systemName: Self.symbol(item.match.state))
                }
            }
            .font(.title3).foregroundStyle(tint).frame(width: 28)
            .accessibilityLabel(Self.name(item.match.state))
            VStack(alignment: .leading, spacing: 3) {
                Text(item.song.title).font(.headline).lineLimit(1)
                    .foregroundStyle(
                        item.included || item.match.state == .pending ? .primary : .secondary)
                Text(item.song.artistLine.isEmpty ? " " : item.song.artistLine)
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                if let track = item.match.track, item.song.track == nil {
                    Label(Self.line(track, for: item.song), systemImage: "arrow.turn.down.right")
                        .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let duration = item.song.duration ?? item.match.track?.durationSeconds {
                ZStack(alignment: .trailing) {
                    Text(verbatim: "00:00").hidden()
                    Text(formatTrackDuration(duration))
                }
                .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    /// "`title · artist · platform`" (`:450-458`).
    static func line(_ track: PlaylistTrack) -> String {
        ([track.title, track.artist ?? ""] + [platform(track)].compactMap { $0 })
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The catalog song picked for `song`: only its catalog when
    /// it carries the same names, else its names too (`:450-458`).
    static func line(_ track: PlaylistTrack, for song: MusicImportSong) -> String {
        let same = MusicPlaylistMatching.fold(track.title) == MusicPlaylistMatching.fold(song.title)
            && MusicPlaylistMatching.fold(track.artist ?? "")
                == MusicPlaylistMatching.fold(song.artistLine)
        return same ? (platform(track) ?? line(track)) : line(track)
    }

    /// The first catalog the track carries an ID for, in
    /// match order — the Aloha form of Yingxia's
    /// `MusicPlatform.allCases.first { track.ids[$0] != nil }`
    /// (`:892-896`); `PlaylistTrack` carries its IDs in
    /// `allSongIDs` (`Models.swift`). (1.0.99, G11) Yingxia's
    /// order is qq, netease, migu, kuwo (`MusicModels.swift:4-7`):
    /// a Kuwo+Migu track reads "Migu Music", not "Kuwo Music".
    static func platform(_ track: PlaylistTrack) -> String? {
        [.qq, .netease, .migu, .kuwo].first { track.allSongIDs[$0] != nil }
            .map { L.platformName($0) }
    }
}

/// A song's match, and the other songs found for it: pick one,
/// or put the song in or leave it out
/// (`MusicImportChoiceView`, `:467-547`).
struct MusicImportChoiceView: View {
    let id: Int
    let session: MusicPlaylistImportSession
    let accent: Color

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if session.items.indices.contains(id) {
                    let item = session.items[id]
                    Text([item.song.artistLine, item.song.album ?? ""]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Label(
                            MusicImportRow.name(item.match.state),
                            systemImage: MusicImportRow.symbol(item.match.state))
                        .font(.subheadline.weight(.semibold))
                        if let duration = item.song.duration {
                            Text(formatTrackDuration(duration))
                                .font(.subheadline).monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.bottom, 8)
                    if item.match.track != nil {
                        Button {
                            session.setIncluded(!item.included, for: id)
                        } label: {
                            ControlButtonLabel(
                                title: L.string(
                                    item.included ? "music.import.leaveOut" : "music.import.include"),
                                systemImage: item.included ? "minus.circle" : "plus.circle")
                        }
                        .buttonStyle(GlassButtonStyle())
                        .padding(.bottom, 16)
                    }
                    if let track = item.match.track {
                        Text(L.string("music.import.picked"))
                            .font(.headline).padding(.bottom, 6)
                        choice(track, picked: true)
                    }
                    let others = item.match.candidates
                    if !others.isEmpty {
                        Text(L.string("music.import.otherSongs"))
                            .font(.headline).padding(.top, 16).padding(.bottom, 6)
                        ForEach(others) { track in choice(track, picked: false) }
                    } else if item.match.track == nil {
                        emptyState(
                            symbol: "magnifyingglass",
                            title: L.string("music.import.noSongsFound"),
                            message: L.string("music.import.noSongsFoundMessage"),
                            settings: nil)
                    }
                }
            }
            .padding(.horizontal, 16)
        }
        .navigationTitle(session.items.indices.contains(id) ? session.items[id].song.title : "")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func choice(_ track: PlaylistTrack, picked: Bool) -> some View {
        Button {
            if !picked { session.choose(track, for: id) }
            dismiss()
        } label: {
            HStack(spacing: 14) {
                if let cover = track.coverURL {
                    CachedCoverImage(url: cover) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.secondary.opacity(0.2)
                    }
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                } else {
                    Image(systemName: "music.note")
                        .foregroundStyle(.secondary)
                        .frame(width: 48, height: 48)
                        .background(Color.secondary.opacity(0.2))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title).font(.headline).lineLimit(1)
                    Text(String(MusicImportRow.line(track).dropFirst(track.title.count + 3)))
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    if let album = track.album {
                        Text(album).font(.footnote).foregroundStyle(.tertiary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                // (1.0.99, G7) Yingxia `MusicImportChoiceView.choice`
                // (`MusicPlaylistImportView.swift:535`, HEAD 1e1ac37):
                // the version pills sit between the spacer and the
                // checkmark, so the reader can tell the live cut
                // from the studio one before choosing. Same pill
                // as the search row (Yingxia `Pill`,
                // `GlassKit.swift:994`).
                ForEach(MusicTrackRow.versionTagLabels(for: track.tags), id: \.self) { tag in
                    Text(tag)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .glassSurface(.regular.tint(.secondary.opacity(0.15)), in: Capsule())
                }
                if picked {
                    Image(systemName: "checkmark").font(.headline).foregroundStyle(accent)
                }
                if let duration = track.durationSeconds {
                    Text(formatTrackDuration(duration))
                        .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// "Import Playlist", a button that opens the page (Yingxia
/// `MusicImportPlaylistLink`, `App/MusicPlaylistImportView.swift:549-556`,
/// HEAD 903fe33: RouteLink + `Label(title, square.and.arrow.down)`
/// + `.controlButton()` + accessibilityIdentifier `music.import`).
/// (1.0.110) A Button + destination with a spelled-out
/// `ControlButtonLabel`, not a NavigationLink + `Label`: its only
/// home is the My Playlists button row, and that page is a List —
/// inside a List row the NavigationLink got disclosure-row
/// treatment (chevron, no capsule) and the raw `Label` lost its
/// text on Jack's device (1.0.109 screenshot), the same List-row
/// Label misrendering `ControlButtonLabel` exists for
/// (GlassKit.swift). Yingxia's page is a ScrollView, where its
/// form renders as written.
struct MusicImportPlaylistLink: View {
    let viewModel: AlohaViewModel
    @State private var showsImport = false

    var body: some View {
        Button {
            showsImport = true
        } label: {
            ControlButtonLabel(title: L.string("music.import.title"), systemImage: "square.and.arrow.down")
        }
        .buttonStyle(GlassButtonStyle())
        .accessibilityIdentifier("music.import")
        .navigationDestination(isPresented: $showsImport) {
            MusicPlaylistImportView(viewModel: viewModel)
        }
    }
}

/// Shown above Music's search results while the field holds a
/// playlist link or several lines of songs
/// (`MusicImportSuggestion`, `:558-587`). Opens the page with
/// the text as `initialText`.
struct MusicImportSuggestion: View {
    let text: String
    let viewModel: AlohaViewModel
    let onOpen: (String) -> Void

    var body: some View {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let link = MusicPlaylistLinks.find(in: trimmed)
        if link != nil || trimmed.contains("\n") {
            Button { onOpen(trimmed) } label: {
                HStack(spacing: 14) {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 48 * 0.38, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 48, height: 48)
                        .background(
                            viewModel.player.themeAccent.gradient,
                            in: RoundedRectangle(cornerRadius: 48 * 0.3, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L.string("music.import.title"))
                            .font(.headline).lineLimit(1).foregroundStyle(.primary)
                        Text(link.map {
                            String(format: L.string("search.importSuggestion"), $0.service.name)
                        } ?? L.string("music.import.songList"))
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("music.import.suggestion")
        }
    }
}
