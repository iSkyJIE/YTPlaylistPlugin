import SwiftUI
import Foundation

// MARK: - Lyrics (1.0.9, Yingxia `MusicLyricsChoice` /
// `MusicNowPlayingPanels` / `MusicOnlineTTML`, adapted)
//
// The Now Playing lyrics panel: timed lines that scroll with the
// song, the current line highlighted (and the current word, when
// the lyric carries word timings — plain LRC, enhanced LRC, or
// TTML word timings from `LyricParser.parseTTML`), tap a line to
// seek there. A track without lyrics shows the empty state in
// place — never an error. The mirror editor lets the user paste
// or correct the lyric for the current track; a mirrored lyric
// always wins over the online one and is stored locally (see
// `LyricsMirrorStore`).
//
// Panel (§3, Yingxia `MusicNowPlayingLyrics`,
// `MusicNowPlayingPanels.swift:10-56`): 28pt bold lines,
// leading-aligned, the current line bright white, the rest
// at 0.32; translation 17pt semibold under the line
// (15pt when the panel renders at 22pt, Yingxia's lyrics
// sheet size, `MusicPlayerViews.swift:341-342`); lines 24pt
// apart; the current line held at 30% of the panel height;
// the panel's edges fade instead of cutting the lines;
// footer "歌词来自 %@" inside the scroll, `.caption`
// secondary. The "歌词时间…" adjust bar lives in its own
// sheet (see `LyricsTimeAdjustView`); the editor opens
// from the Now Playing "…" menu, not from this panel.
// (The standalone lyrics page that used to sit here is
// deleted in 1.0.42 — it had no call sites; see the note
// above `LyricsTimeAdjustRow`.)
//
// TTML: the loader's TTML source (model layer,
// `TTMLLyricsSource`) does the whole online-TTML path — mirror
// template first (QQ before NetEase, IDs percent-encoded,
// `%p` = ncm-lyrics / qq-lyrics, word-timed acceptance gate),
// then the official AMLL service (ID lookup, then title
// search). Any TTML failure falls back to LRC silently, and
// mirrored lyrics always win. The old mirror-only fetch that
// lived here was replaced by that tested path (1.0.9).
// Translation lines: the lyric model carries no translation
// field, so no translation row is shown (see the report).

@MainActor
final class LyricsStore: ObservableObject {
    @Published private(set) var lyrics: Lyrics?
    @Published private(set) var isLoading = false
    /// Manual lyric-time offset in seconds (±0.5 s steps, see
    /// `LyricsTimeAdjustView`): added to the playhead when
    /// picking the current line, subtracted when seeking to one.
    @Published var timeOffset: Double = 0
    /// Simplified / Traditional display toggle (1.0.9): when on,
    /// displayed lines run through the Hant→Hans transform.
    /// Display-only — the stored lyric is untouched.
    @Published var useSimplifiedChinese = false

    /// Settings for the online-TTML switch + mirror URL (1.0.9).
    /// Set by PlayerViewModel, which owns both stores.
    var settingsStore: PluginSettingsStore?

    private let mirror: LyricsMirrorStore
    private let session: URLSession
    private var loadedTrackKey: String?
    /// Per-track lyric-time offsets, persisted in UserDefaults
    /// (Yingxia `musicLyricsOffsets`, namespaced under `aloha.`).
    private static let lyricsOffsetsKey = "aloha.lyricsOffsets"

    init(mirror: LyricsMirrorStore, session: URLSession = .shared) {
        self.mirror = mirror
        self.session = session
    }

    /// The loader for one load, built from the current settings
    /// so toggling the TTML switch or mirror URL takes effect
    /// without a restart. The TTML source is nil-safe: with the
    /// switch off it never fetches, and the LRC path runs
    /// exactly as before.
    private func loader() -> LyricsLoader {
        let settings = settingsStore?.settings
        let ttml = TTMLLyricsSource(
            enabled: settings?.onlineTTMLLyrics ?? false,
            mirrorTemplate: settings?.ttmlMirrorURL,
            session: session
        )
        return LyricsLoader(mirror: mirror, session: session, ttml: ttml)
    }

    /// Load the lyric for a track (no-op when it is already the
    /// loaded one). Mirrored lyrics win over online ones; a track
    /// with no lyric anywhere ends with `lyrics == nil`. The
    /// track's saved time offset is restored here, so an offset
    /// adjusted for this song returns when it plays again
    /// (Yingxia `MusicLyricsChoice.offset(for:)`).
    func load(for track: PlaylistTrack?) async {
        let key = track.map { LyricsMirrorStore.trackKey($0) }
        guard key != loadedTrackKey else { return }
        loadedTrackKey = key
        timeOffset = key.map { Self.savedTimeOffset(for: $0) } ?? 0
        lyrics = nil
        guard let track else { return }
        isLoading = true
        defer { isLoading = false }
        lyrics = await loader().load(track: track)
    }

    /// Forget the loaded track (after a mirror save / delete, so
    /// the next load re-reads).
    func invalidate() {
        loadedTrackKey = nil
    }

    /// The line playing at `time`, for the highlight.
    func lineIndex(at time: Double) -> Int? {
        lyrics?.lineIndex(at: time)
    }

    /// Whether the loaded lyric has line timings at all (the
    /// "歌词时间…" menu item only shows then). Unsynced lyrics
    /// (plain text, `synced == false`) have no timings to adjust.
    var hasSyncedLyrics: Bool {
        guard let lyrics, lyrics.synced, !lyrics.lines.isEmpty else { return false }
        return true
    }

    /// Whether the loaded lyric contains Chinese (the
    /// simplified / traditional menu item only shows then).
    var lyricsContainChinese: Bool {
        guard let lyrics else { return false }
        return lyrics.lines.contains { line in
            line.text.unicodeScalars.contains { scalar in
                (0x4E00...0x9FFF).contains(scalar.value)
            }
        }
    }

    /// Display text for a line: the original, or simplified
    /// Chinese when the toggle is on.
    func displayText(_ text: String) -> String {
        guard useSimplifiedChinese else { return text }
        return text.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? text
    }

    /// The source label for the panel footer: the platform name
    /// for online lyrics, the localized mirror label for a
    /// user-pasted lyric.
    var sourceLabel: String {
        guard let lyrics else { return "" }
        if lyrics.isMirrored { return L.string("lyrics.mirrorSource") }
        return lyrics.sourceLabel
    }

    /// The raw mirrored LRC text for the editor, or the online
    /// lyric re-rendered as LRC text (so the user edits from what
    /// they see, not from an empty box).
    func editorText(for track: PlaylistTrack) async -> String {
        if let raw = await mirror.rawText(for: track) { return raw }
        guard let lyrics else { return "" }
        return lyrics.lines.map { line in
            "[\(formatLRCtime(line.time))] \(line.text)"
        }.joined(separator: "\n")
    }

    /// Save the editor text as this track's mirrored lyric (an
    /// empty text deletes the mirror) and reload.
    func saveMirror(_ text: String, for track: PlaylistTrack) async throws {
        try await mirror.save(text, for: track)
        invalidate()
        await load(for: track)
    }

    /// Delete the mirrored lyric (back to the online lyric).
    func removeMirror(for track: PlaylistTrack) async throws {
        try await mirror.remove(for: track)
        invalidate()
        await load(for: track)
    }

    /// Nudge the lyric-time offset by `delta` seconds, clamped
    /// to ±10 s (Yingxia `MusicLyricsChoice.offsetLimit`) and
    /// saved per track (Yingxia `musicLyricsOffsets`): the
    /// offset survives a restart and returns when the song
    /// plays again. A zero offset removes the saved entry.
    func adjustTimeOffset(by delta: Double) {
        timeOffset = min(10, max(-10, timeOffset + delta))
        saveTimeOffset()
    }

    /// Reset the lyric-time offset to zero.
    func resetTimeOffset() {
        timeOffset = 0
        saveTimeOffset()
    }

    /// Persist the offset for the loaded track, or clear it at
    /// zero (Yingxia `MusicLyricsChoice`, `offsetsKey =
    /// "musicLyricsOffsets"`, namespaced here under `aloha.`).
    private func saveTimeOffset() {
        guard let key = loadedTrackKey else { return }
        var offsets = UserDefaults.standard.dictionary(forKey: Self.lyricsOffsetsKey) as? [String: Double] ?? [:]
        let rounded = (timeOffset * 10).rounded() / 10
        if rounded == 0 {
            offsets.removeValue(forKey: key)
        } else {
            offsets[key] = rounded
        }
        UserDefaults.standard.set(offsets, forKey: Self.lyricsOffsetsKey)
    }

    /// The saved offset for a track key, or 0.
    private static func savedTimeOffset(for key: String) -> Double {
        (UserDefaults.standard.dictionary(forKey: Self.lyricsOffsetsKey) as? [String: Double])?[key] ?? 0
    }

    private func formatLRCtime(_ seconds: Double) -> String {
        let total = Int(seconds)
        let minutes = total / 60
        let secs = total % 60
        let hundredths = Int((seconds - Double(total)) * 100)
        return String(format: "%02d:%02d.%02d", minutes, secs, hundredths)
    }
}

// MARK: - Lyrics panel

/// Scrolling lyric lines for Now Playing. The current line is
/// bright white and bold; the rest are dimmed to 0.32, all at
/// the same size. Word-timed lines highlight the current word.
/// Tapping a line seeks there. Auto-scrolls so the current line
/// sits at 30% of the panel height. Footer: "歌词来自 %@".
struct LyricsPanelView: View {
    @ObservedObject var store: LyricsStore
    let player: PlayerViewModel
    /// Display size: 28pt in the Now Playing panel, 22pt on the
    /// standalone lyrics page.
    var fontSize: CGFloat = 28
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The translation size for this panel size (Yingxia
    /// `MusicNowPlayingPanels.swift:24-25`: 17pt under a 28pt
    /// line; `MusicPlayerViews.swift:341-342`: 15pt under a 22pt
    /// line).
    private var translationSize: CGFloat { fontSize >= 28 ? 17 : 15 }

    var body: some View {
        VStack(spacing: 0) {
            if store.isLoading {
                // Yingxia (`MusicNowPlayingPanels.swift:64-65`): a
                // bare spinner filling the panel — no label.
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let lyrics = store.lyrics {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 24) {
                            ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { index, line in
                                lyricLine(line, index: index)
                                    .id(index)
                                    .onTapGesture {
                                        // Unsynced lines have no
                                        // time to seek to.
                                        guard lyrics.synced else { return }
                                        player.seek(to: line.time - store.timeOffset)
                                    }
                            }
                            // Yingxia's footer, inside the scroll:
                            // `.caption` secondary, 8pt below the
                            // last line.
                            Text(String(format: L.string("lyrics.source"), store.sourceLabel))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.top, 8)
                        }
                        .padding(.vertical, 28)
                    }
                    // The lines fade in and out at the panel's
                    // edges instead of being cut (Yingxia
                    // `MusicNowPlayingPanels.swift:47-50`).
                    .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.07),
                                                 .init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                                         startPoint: .top, endPoint: .bottom))
                    .onChange(of: player.currentTime) { _ in
                        // Unsynced lyrics have no current line to
                        // follow — no highlight, no auto-scroll.
                        guard lyrics.synced,
                              let index = store.lineIndex(at: player.currentTime + store.timeOffset) else { return }
                        withAnimation(.easeOut(duration: 0.4)) {
                            proxy.scrollTo(index, anchor: UnitPoint(x: 0.5, y: 0.3))
                        }
                    }
                }
            } else {
                // Yingxia `EmptyResults` (`MusicNowPlayingPanels.swift:51-53`):
                // symbol + title + message, filling the panel.
                VStack(alignment: .center, spacing: 12) {
                    Image(systemName: "quote.bubble")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text(L.string("lyrics.none"))
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)
                    // Yingxia `StateMessage` (`StateViews.swift:89`):
                    // the message is 15pt secondary, centred.
                    Text(L.string("lyrics.noneMessage"))
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    /// One line: plain text, or word-by-word when the lyric
    /// carries word timings (the current word is bright, the
    /// rest dimmed). A translation line, when the catalog
    /// supplied one, sits under the line in smaller semibold
    /// text (Yingxia `MusicLyricRow` / `MusicLyricText`,
    /// `MusicWordLyrics.swift:45-78,119-167`).
    @ViewBuilder
    private func lyricLine(_ line: LyricLine, index: Int) -> some View {
        // Yingxia `MusicLyricText` (`MusicWordLyrics.swift:162-165`): a line is lit when it is the
        // current one OR the lyric is unsynced (`active || !synced`) — unsynced lyrics show every
        // line at full opacity, none dimmed. Only synced, non-current lines fade to 0.32.
        let synced = store.lyrics?.synced ?? true
        let isCurrent = synced && store.lineIndex(at: player.currentTime + store.timeOffset) == index
        let lit = isCurrent || !synced
        // Yingxia: every line the same size and bold; only the
        // opacity separates the line being sung (1) from the
        // rest (0.32). Word-timed lines use the same bold font
        // in the canvas (`CTFontCreateUIFontForLanguage
        // (.emphasizedSystem, ...)`), dimmed the same way.
        let dimmed = Color.white.opacity(0.32)
        VStack(alignment: .leading, spacing: 4) {
            if line.words.isEmpty {
                Text(store.displayText(line.text.isEmpty ? "♪" : line.text))
                    .font(.system(size: fontSize, weight: .bold))
                    .foregroundStyle(lit ? .white : dimmed)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                // The current word is the last one whose start is at
                // or before now - earlier words go dim again.
                let currentWordIndex = line.words.lastIndex(where: { $0.time <= player.currentTime + store.timeOffset })
                HStack(spacing: 0) {
                    ForEach(Array(line.words.enumerated()), id: \.offset) { wordIndex, word in
                        let isWordCurrent = isCurrent && currentWordIndex == wordIndex
                        Text(store.displayText(word.text))
                            .font(.system(size: fontSize, weight: .bold))
                            .foregroundStyle(isWordCurrent ? .white : dimmed)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let translation = line.translation, !translation.isEmpty {
                Text(store.displayText(translation))
                    .font(.system(size: translationSize, weight: .semibold))
                    .foregroundStyle(lit ? .white : dimmed)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        // A word-timed line that is not being sung shrinks a
        // touch (Yingxia `MusicNowPlayingPanels.swift:39-40`).
        .scaleEffect(!reduceMotion && synced && !line.words.isEmpty && !isCurrent ? 0.97 : 1, anchor: .leading)
    }
}

// NOTE (1.0.42): the standalone lyrics page (`MusicLyricsView`) that used to live here is deleted —
// it had zero call sites (the lyrics live in the Now Playing panel, `LyricsPanelView`), and its
// "选择歌词…" button opened the editor under the candidate picker's label while no picker exists
// (Yingxia `MusicLyricsPicker` is still unported — see the 1.0.42 gap note). The editor stays
// reachable from the Now Playing "…" menu.

// MARK: - Lyric time adjust

/// The "歌词时间…" adjuster (Yingxia `MusicLyricsTiming`,
/// `MusicPlayerViews.swift:699-718`): ±0.5 s steps and a reset.
/// The offset shifts which line is current (and where a tap seeks).
/// The step buttons are glass capsules (`controlButton`); the
/// offset reads `.callout` medium monospaced secondary, 110pt
/// wide; Reset only shows while an offset is set.
struct LyricsTimeAdjustRow: View {
    @ObservedObject var store: LyricsStore

    var body: some View {
        HStack(spacing: 12) {
            Button {
                store.adjustTimeOffset(by: -0.5)
            } label: {
                Label(L.string("lyrics.later"), systemImage: "minus")
            }
            .buttonStyle(GlassButtonStyle())
            Text(offsetLabel)
                .font(.callout.weight(.medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 110)
            Button {
                store.adjustTimeOffset(by: 0.5)
            } label: {
                Label(L.string("lyrics.earlier"), systemImage: "plus")
            }
            .buttonStyle(GlassButtonStyle())
            if store.timeOffset != 0 {
                Button(L.string("lyrics.timeReset")) {
                    store.resetTimeOffset()
                }
                .buttonStyle(GlassButtonStyle())
            }
        }
        .labelStyle(.titleAndIcon)
        .frame(maxWidth: .infinity)
    }

    private var offsetLabel: String {
        // Yingxia `MusicLyricsTiming`
        // (`MusicPlayerViews.swift:708`): "Lyrics in sync" at
        // zero — the key exists (`lyrics.inSync`, matching
        // Yingxia's zh "歌词未调整").
        if store.timeOffset == 0 { return L.string("lyrics.inSync") }
        return String(format: "%+.1f s", store.timeOffset)
    }
}

/// The same adjuster as a sheet (from the Now Playing "..."
/// menu's "歌词时间…" item).
struct LyricsTimeAdjustView: View {
    @ObservedObject var store: LyricsStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                // (1.0.47: the hint line is deleted — Yingxia
                // has no timing sheet and no such hint; the
                // "歌词延后 / 歌词提前" buttons explain the row
                // themselves.)
                LyricsTimeAdjustRow(store: store)
                Spacer()
            }
            .padding()
            .navigationTitle(L.string("nowplaying.lyricsTime"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L.string("lyrics.save")) { dismiss() }
                }
            }
        }
    }
}

// MARK: - Mirror editor

/// Paste or correct the lyric for one track. Saving stores it as
/// the track's mirrored lyric (it wins over the online lyric);
/// "Restore online" deletes the mirror.
struct LyricsEditorView: View {
    @ObservedObject var store: LyricsStore
    let track: PlaylistTrack
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var isLoading = true
    @State private var messageKey: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if isLoading {
                    ProgressView(L.string("lyrics.loading"))
                        .padding()
                } else {
                    TextEditor(text: $text)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(4)
                }
                if let messageKey {
                    Text(L.string(messageKey))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal)
                }
            }
            .navigationTitle(L.string("lyrics.editorTitle"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L.string("lyrics.cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L.string("lyrics.save")) {
                        Task {
                            do {
                                try await store.saveMirror(text, for: track)
                                messageKey = "lyrics.saved"
                                dismiss()
                            } catch {
                                messageKey = "lyrics.saveFailed"
                            }
                        }
                    }
                    .disabled(isLoading)
                }
                ToolbarItem(placement: .bottomBar) {
                    Button(L.string("lyrics.restoreOnline")) {
                        Task {
                            do {
                                try await store.removeMirror(for: track)
                                messageKey = "lyrics.restored"
                                dismiss()
                            } catch {
                                messageKey = "lyrics.saveFailed"
                            }
                        }
                    }
                    .disabled(isLoading)
                }
            }
            .task {
                text = await store.editorText(for: track)
                isLoading = false
            }
        }
    }
}
