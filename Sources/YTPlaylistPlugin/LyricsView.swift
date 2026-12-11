import SwiftUI
import Foundation
import GnoixPluginKit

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
// secondary. The "歌词时间…" adjust bar sits over this
// panel when the "…" menu asks for it (see
// `LyricsTimingBar`); the editor opens from the Now
// Playing "…" menu, not from this panel.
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

/// Which Chinese script lyrics display in (Yingxia `NovelScript`, `Sources/TVCore/NovelReaderStyle.swift:9-40`):
/// Automatic (the lyric as written, or the app language's script — Simplified under a Chinese UI),
/// Traditional, or Simplified. Display-only — the stored lyric is untouched.
enum LyricsScript: String, CaseIterable, Identifiable {
    case automatic = ""
    case traditional
    case simplified

    var id: Self { self }

    /// The label for the menu picker (Yingxia `MusicLyricsScriptPicker.title`, `App/MusicPlayerViews.swift:429-435`).
    var label: String {
        switch self {
        case .automatic: return L.string("lyrics.script.automatic")
        case .traditional: return L.string("lyrics.script.traditional")
        case .simplified: return L.string("lyrics.script.simplified")
        }
    }

    /// The script lyrics show in for an app language: Traditional for zh-Hant, Simplified for zh-Hans, and as the
    /// catalog lists them for any other language (Yingxia `MusicLyrics.script(forAppLanguage:)`).
    /// Aloha ships only English and Simplified Chinese, so the app language here is one of those two.
    static func forAppLanguage(_ language: String) -> LyricsScript {
        switch language {
        case "zh-Hant": return .traditional
        case "zh-Hans": return .simplified
        default: return .automatic
        }
    }

    /// The effective script for a preference: Automatic follows the app language, anything else is itself
    /// (Yingxia `MusicLyrics.script(preference:appLanguage:)`).
    static func effective(_ preference: LyricsScript, appLanguage: String) -> LyricsScript {
        preference == .automatic ? forAppLanguage(appLanguage) : preference
    }

    private var transform: StringTransform? {
        switch self {
        case .automatic: return nil
        case .traditional: return StringTransform("Hans-Hant")
        case .simplified: return StringTransform("Hant-Hans")
        }
    }

    /// The text as this script shows it (Yingxia `NovelScript.convert`): Automatic leaves it alone; the other
    /// two convert it — but only when the text is Chinese (Yingxia `MusicLyrics.isChinese`: Han characters
    /// outweigh any kana/hangul ten to one), so a Japanese song keeps its kanji.
    func convert(_ text: String) -> String {
        guard let transform, Self.isChinese(text) else { return text }
        return text.applyingTransform(transform, reverse: false) ?? text
    }

    /// Whether a text is Chinese (Yingxia `MusicLyrics.isChinese`, `Sources/TVCore/MusicLyrics.swift:255-267`).
    static func isChinese(_ text: String) -> Bool {
        var han = 0, other = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF, 0x20000...0x2A6DF: han += 1
            case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9D, 0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7AF: other += 1
            default: break
            }
        }
        return han > 0 && other * 10 < han
    }
}

@MainActor
final class LyricsStore: ObservableObject {
    @Published private(set) var lyrics: Lyrics?
    @Published private(set) var isLoading = false
    /// Manual lyric-time offset in seconds (±0.5 s steps, see
    /// `LyricsTimingBar`): added to the playhead when
    /// picking the current line, subtracted when seeking to one.
    @Published var timeOffset: Double = 0
    /// Which Chinese script lyrics display in (Yingxia `NovelScript`, persisted under `musicLyricsScript`,
    /// namespaced here under `aloha.`). Automatic follows the app language — Simplified under a Chinese UI —
    /// so the effective script is resolved in `displayText`. Display-only — the stored lyric is untouched.
    @Published var script: LyricsScript = LyricsScript(rawValue: UserDefaults.standard.string(forKey: "aloha.musicLyricsScript") ?? "") ?? .automatic {
        // (1.0.102) Literal key here, not `Self.lyricsScriptKey`: a covariant
        // `Self` cannot be referenced from a stored property initializer
        // (Build #383). The `didSet` below still uses `Self.lyricsScriptKey`.
        didSet {
            UserDefaults.standard.set(script.rawValue, forKey: Self.lyricsScriptKey)
        }
    }
    private static let lyricsScriptKey = "aloha.musicLyricsScript"

    /// Settings for the online-TTML switch + mirror URL (1.0.9).
    /// Set by PlayerViewModel, which owns both stores.
    var settingsStore: PluginSettingsStore?

    /// Imported TTML lyrics (1.0.102). Set by the module, which
    /// owns the store — the same threading as `settingsStore`.
    var importedStore: LyricsImportedStore?

    /// The lyrics picked for the loaded track, if any (Yingxia
    /// `MusicPlaybackSession.lyricsChoice`,
    /// `App/MusicPlaybackSession.swift:341`). Persisted per track
    /// (see `lyricsChoicesKey`); the picker reads it for its
    /// checkmark.
    @Published private(set) var pickedCandidate: MusicLyricsCandidate?
    /// Whether the loaded track has an imported TTML lyric
    /// (Yingxia `usesImportedLyrics`,
    /// `App/MusicPlaybackSession.swift:344-346`).
    @Published private(set) var hasImportedLyrics = false

    /// The lyric saved with a cached song, if it has one — set by
    /// PlayerViewModel from the downloads store (1.0.81). (1.0.100)
    /// It stands instead of the catalog lookup: `load` asks only
    /// the mirror and the online TTML source over it, so a
    /// mirrored lyric or a fresh online TTML lyric still wins
    /// over the saved one; offline both return nil and the saved
    /// lyric stays.
    var savedLyrics: ((PlaylistTrack) -> Lyrics?)?

    private let mirror: LyricsMirrorStore
    private let session: URLSession
    private var loadedTrackKey: String?
    /// Per-track lyric-time offsets, persisted in UserDefaults
    /// (Yingxia `musicLyricsOffsets`, namespaced under `aloha.`).
    private static let lyricsOffsetsKey = "aloha.lyricsOffsets"
    /// Per-track lyric picks, persisted in UserDefaults as one
    /// JSON blob per track (Yingxia `MusicLyricsPreferences`,
    /// `choicesKey = "musicLyricsChoices"`, namespaced here
    /// under `aloha.`).
    private static let lyricsChoicesKey = "aloha.lyricsChoices"

    init(mirror: LyricsMirrorStore, imported: LyricsImportedStore? = nil, session: URLSession = .shared) {
        self.mirror = mirror
        self.importedStore = imported
        self.session = session
    }

    /// The loader for one load, built from the current settings
    /// so toggling the TTML switch or mirror URL takes effect
    /// without a restart. The TTML source is nil-safe: with the
    /// switch off it never fetches, and the LRC path runs
    /// exactly as before. (1.0.102) The listener's own lyrics
    /// server is built the same way: only when it is switched on
    /// with a valid address does the loader ask it.
    private func loader() -> LyricsLoader {
        let settings = settingsStore?.settings
        let ttml = TTMLLyricsSource(
            enabled: settings?.onlineTTMLLyrics ?? false,
            mirrorTemplate: settings?.ttmlMirrorURL,
            session: session
        )
        let apiSettings = MusicLyricsAPISettings(
            enabled: settings?.lyricsAPIEnabled ?? false,
            address: settings?.lyricsAPIAddress ?? ""
        )
        let api = apiSettings.isActive ? MusicLyricsAPISource(settings: apiSettings, session: session) : nil
        return LyricsLoader(mirror: mirror, session: session, ttml: ttml, api: api)
    }

    /// Fetch the lyric for a track without touching the loaded
    /// state (1.0.81): the download finisher saves it beside the
    /// song. Same loader as playback (mirror, then TTML, then
    /// the catalog IDs, then keyword search), but the panel
    /// keeps whatever it is showing.
    func fetchLyrics(for track: PlaylistTrack) async -> Lyrics? {
        await loader().load(track: track)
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
        pickedCandidate = nil
        hasImportedLyrics = false
        lyrics = nil
        guard let track else { return }
        // (1.0.102) A picked or imported lyric comes first, even
        // before a saved song's own — Yingxia `loadLyrics`
        // (`App/MusicPlaybackSession.swift:1126-1130`): the chosen
        // lyrics are tried before the saved/catalog ones. A saved
        // choice that no longer loads falls through to the
        // automatic lyric (`chosenLyrics` returns nil).
        let loader = loader()
        if let mirrored = await loader.mirror.lyrics(for: track) {
            lyrics = mirrored
            isLoading = false
            return
        }
        if let importedStore, let imported = await importedStore.lyrics(for: track) {
            hasImportedLyrics = true
            lyrics = imported
            isLoading = false
            return
        }
        if let choice = choice(for: track) {
            pickedCandidate = choice
            if let picked = try? await loader.lyricFetch(choice.platform, choice.songID) {
                lyrics = picked
                isLoading = false
                return
            }
            pickedCandidate = nil
        }
        // (1.0.81) A cached song's own lyric shows at once —
        // Yingxia `loadLyrics`
        // (`App/MusicPlaybackSession.swift:1126-1148`): the saved
        // lyric is the baseline in the race with online TTML,
        // which wins when it arrives. (1.0.100) The baseline now
        // stands instead of the catalog lookup: Yingxia's
        // non-online branch returns the saved lyric, else the own
        // lyric, else the catalog lookup (`:1142`) — so when a
        // saved/own lyric exists the loader's catalog-ID fetch
        // and keyword search do not run at all. Only a lyric the
        // listener picked (mirror, #3995) or a fresh online TTML
        // lyric may replace it, so those two are asked directly;
        // offline both return nil and the saved lyric stays on
        // screen.
        if let saved = savedLyrics?(track) {
            lyrics = saved
            if let mirrored = await loader.mirror.lyrics(for: track) {
                lyrics = mirrored
            } else if let ttml = loader.ttml, let online = await ttml.lyrics(for: track) {
                lyrics = online
            }
            isLoading = false
            return
        }
        isLoading = true
        if let loaded = await loader.load(track: track), loaded != lyrics {
            lyrics = loaded
        }
        isLoading = false
    }

    /// Whether `track` is the track this store loaded — a pick or
    /// import only applies to it (Yingxia's pick methods guard
    /// `track?.id == songID`, `App/MusicPlaybackSession.swift:393,447`).
    func isLoaded(_ track: PlaylistTrack) -> Bool {
        guard let key = loadedTrackKey else { return false }
        return key == LyricsMirrorStore.trackKey(track)
    }

    /// The lyric picked for a track, if any (Yingxia
    /// `MusicLyricsPreferences.choice(for:)`,
    /// `Sources/TVCore/MusicLyricsChoice.swift:153-156`).
    func choice(for track: PlaylistTrack) -> MusicLyricsCandidate? {
        guard let data = (UserDefaults.standard.dictionary(forKey: Self.lyricsChoicesKey) as? [String: Data])?[LyricsMirrorStore.trackKey(track)] else { return nil }
        return try? JSONDecoder().decode(MusicLyricsCandidate.self, from: data)
    }

    /// Keeps a pick for a track; nil goes back to the lyrics
    /// found by themselves — and forgets any import too
    /// (Yingxia `MusicLyricsPreferences.setChoice`,
    /// `Sources/TVCore/MusicLyricsChoice.swift:159-164`).
    func setChoice(_ candidate: MusicLyricsCandidate?, for track: PlaylistTrack) {
        var choices = UserDefaults.standard.dictionary(forKey: Self.lyricsChoicesKey) as? [String: Data] ?? [:]
        let key = LyricsMirrorStore.trackKey(track)
        if let candidate, let data = try? JSONEncoder().encode(candidate) {
            choices[key] = data
        } else {
            choices.removeValue(forKey: key)
        }
        UserDefaults.standard.set(choices, forKey: Self.lyricsChoicesKey)
    }

    /// Shows `candidate`'s lyrics for this song from now on
    /// (Yingxia `useLyrics`,
    /// `App/MusicPlaybackSession.swift:392-415`). False, and
    /// nothing changes, when that entry has no lyrics or its
    /// catalog doesn't answer.
    func useLyrics(_ candidate: MusicLyricsCandidate, for track: PlaylistTrack) async -> Bool {
        guard isLoaded(track), !Task.isCancelled else { return false }
        guard let found = try? await loader().lyricFetch(candidate.platform, candidate.songID) else { return false }
        guard isLoaded(track), !Task.isCancelled else { return false }
        setChoice(candidate, for: track)
        await importedStore?.save(nil, for: track)
        pickedCandidate = candidate
        hasImportedLyrics = false
        lyrics = found
        isLoading = false
        return true
    }

    /// Back to the lyrics found by themselves (Yingxia
    /// `useFoundLyrics`, `App/MusicPlaybackSession.swift:421-430`).
    func useFoundLyrics(for track: PlaylistTrack) async {
        guard isLoaded(track) else { return }
        setChoice(nil, for: track)
        await importedStore?.save(nil, for: track)
        pickedCandidate = nil
        hasImportedLyrics = false
        invalidate()
        await load(for: track)
    }

    /// Keeps an imported TTML lyric for the song (Yingxia
    /// `importLyrics`, `App/MusicPlaybackSession.swift:446-483`).
    /// False, and nothing changes, when the lyric can't be kept
    /// or the song changed. The lyric's `sourceLabel` becomes the
    /// file or service name it came from.
    func importLyrics(_ lyrics: Lyrics, name: String, for track: PlaylistTrack) async -> Bool {
        guard isLoaded(track), !Task.isCancelled else { return false }
        var found = lyrics
        found.sourceLabel = name
        guard let importedStore, await importedStore.save(found, for: track) else { return false }
        guard isLoaded(track), !Task.isCancelled else { return false }
        setChoice(nil, for: track)
        pickedCandidate = nil
        hasImportedLyrics = true
        self.lyrics = found
        isLoading = false
        return true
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

    /// Display text for a line: converted to the effective script — Automatic follows the app language
    /// (Yingxia `MusicLyrics.script(preference:appLanguage:)`; Aloha's app language is English or Simplified
    /// Chinese, `LanguageManager.isCurrentlyEnglish()`).
    func displayText(_ text: String) -> String {
        let language = LanguageManager.isCurrentlyEnglish() ? "en" : "zh-Hans"
        return LyricsScript.effective(script, appLanguage: language).convert(text)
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
    /// line), scaled by the listener's lyrics look (1.0.102).
    private var translationSize: CGFloat { (fontSize >= 28 ? 17 : 15) * LyricsLook.shared.scale }

    /// The line size, scaled by the listener's lyrics look
    /// (1.0.102, Yingxia `MusicLyricsLook.scale` — the look
    /// scales each view's own sizes).
    private var scaledFontSize: CGFloat { fontSize * LyricsLook.shared.scale }

    var body: some View {
        let look = LyricsLook.shared
        VStack(spacing: 0) {
            if store.isLoading {
                // Yingxia (`MusicNowPlayingPanels.swift:64-65`): a
                // bare spinner filling the panel — no label.
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let lyrics = store.lyrics {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 24 * look.lineSpacing) {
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
                // Yingxia `EmptyResults` (`MusicNowPlayingPanels.swift:67`):
                // symbol + title + message, filling the panel.
                emptyState(symbol: "quote.bubble", title: L.string("lyrics.none"), message: L.string("lyrics.noneMessage"),
                           settings: player.themeSettings)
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
        // (1.0.102) The look's colours: the listener's sung colour
        // or the style's own bright white, the listener's other-lines
        // colour or the style's own dimmed white; the word being sung
        // takes the highlight colour when one is set, else the sung
        // colour (Yingxia `MusicLyricsLook.sung` / `upcoming` /
        // `highlight`, `App/MusicLyricsLook.swift:138-146`).
        let look = LyricsLook.shared
        let size = scaledFontSize
        let sung = look.sung(.white)
        let dimmed = look.upcoming(.white.opacity(0.32))
        let wordLit = look.highlight ?? sung
        VStack(alignment: .leading, spacing: 4) {
            if line.words.isEmpty {
                Text(store.displayText(line.text.isEmpty ? "♪" : line.text))
                    .font(look.font(size: size, weight: .bold))
                    .foregroundStyle(lit ? sung : dimmed)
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
                            .font(look.font(size: size, weight: .bold))
                            .foregroundStyle(isWordCurrent ? wordLit : dimmed)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let translation = line.translation, !translation.isEmpty {
                Text(store.displayText(translation))
                    .font(look.font(size: translationSize, weight: .semibold))
                    .foregroundStyle(lit ? sung : dimmed)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        // A word-timed line that is not being sung shrinks a
        // touch (Yingxia `MusicNowPlayingPanels.swift:39-40`).
        .scaleEffect(!reduceMotion && synced && !line.words.isEmpty && !isCurrent ? 0.97 : 1, anchor: .leading)
    }
}

/// The standalone lyrics sheet (1.0.48, restored — Yingxia
/// `MusicLyricsView`, `MusicPlayerViews.swift:355-398`): the
/// large panel's lyrics button opens this sheet, not Now Playing
/// (Yingxia `MusicNowPlaying.controls`, `:258`, sets
/// `showsLyrics = true`, presented by `:135`; the lyric line
/// does the same, `:157`). Sheet chrome is Yingxia's
/// `MusicSheet` on iOS (`:814-828`): a NavigationStack with the
/// track title and a Done button. Lines are 22pt with a 15pt
/// translation (`:363-366`); the current line is bold primary,
/// the rest secondary (0.6 when synced — Yingxia
/// `MusicLyricSheetRow`, `MusicWordLyrics.swift:92-129`).
/// The "Choose Lyrics…" picker lives in `LyricsPickerView`
/// (1.0.102, Yingxia `MusicLyricsPicker`); the hand-edit editor
/// stays reachable from the Now Playing "…" menu.
struct LyricsSheetView: View {
    let player: PlayerViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let store = player.lyricsStore {
                    LyricsSheetContent(store: store, player: player)
                } else {
                    LyricsEmptyView(settings: player.themeSettings)
                }
            }
            .navigationTitle(player.currentTrack?.title ?? L.string("lyrics.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L.string("settings.done")) { dismiss() }
                }
            }
        }
    }
}

/// Yingxia `EmptyResults` (`MusicPlayerViews.swift:379`):
/// symbol + title + message, filling the sheet.
private struct LyricsEmptyView: View {
    let settings: PluginSettings

    var body: some View {
        emptyState(symbol: "quote.bubble", title: L.string("lyrics.none"), message: L.string("lyrics.noneMessageSheet"),
                   settings: settings)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The sheet's scrolling lines (Yingxia `MusicLyricLines`,
/// `MusicPlayerViews.swift:440-501`): 22pt lines, 15pt
/// translations, spacing `size * 0.8`, auto-scroll keeping the
/// current line centred, footer "歌词来自 %@" `.caption`
/// tertiary 12pt below the last line, 24pt horizontal / 40pt
/// vertical padding. A Divider and the timing adjuster follow
/// when the lyric is synced (`MusicLyricsView`, `:383-385`).
private struct LyricsSheetContent: View {
    @ObservedObject var store: LyricsStore
    let player: PlayerViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The sheet's line size (22pt), scaled by the listener's
    /// lyrics look (1.0.102, Yingxia `MusicLyricsLook.scale`).
    private var size: CGFloat { 22 * LyricsLook.shared.scale }
    private var translationSize: CGFloat { 15 * LyricsLook.shared.scale }

    /// The line playing now (Yingxia's `currentLyric`).
    private var currentIndex: Int? {
        guard let lyrics = store.lyrics, lyrics.synced else { return nil }
        return store.lineIndex(at: player.currentTime + store.timeOffset)
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if store.isLoading {
                    // Yingxia (`MusicPlayerViews.swift:373-374`):
                    // a bare spinner filling the sheet — no label.
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let lyrics = store.lyrics {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: size * 0.8 * LyricsLook.shared.lineSpacing) {
                                ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { index, line in
                                    sheetLine(line, index: index, synced: lyrics.synced)
                                        .id(index)
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            guard lyrics.synced else { return }
                                            player.seek(to: line.time - store.timeOffset)
                                        }
                                }
                                Text(String(format: L.string("lyrics.source"), store.sourceLabel))
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 12)
                            }
                            .padding(.horizontal, 24)
                            .padding(.vertical, 40)
                        }
                        .task {
                            // Yingxia (`MusicPlayerViews.swift:484-485`):
                            // settle on the current line once laid out.
                            try? await Task.sleep(for: .milliseconds(60))
                            if let index = currentIndex { proxy.scrollTo(index, anchor: .center) }
                        }
                        .onChange(of: currentIndex) { _, index in
                            guard let index else { return }
                            withAnimation(reduceMotion ? nil : .smooth(duration: 0.45)) {
                                proxy.scrollTo(index, anchor: .center)
                            }
                        }
                    }
                } else {
                    LyricsEmptyView(settings: player.themeSettings)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if store.lyrics?.synced == true {
                Divider()
                LyricsTimeAdjustRow(store: store)
                    .padding(.vertical, 10)
            }
        }
    }

    /// One line (Yingxia `MusicLyricSheetRow`,
    /// `MusicWordLyrics.swift:92-129`): the current line bold
    /// primary, the rest semibold secondary (0.6 when synced);
    /// a translation under it in 15pt regular secondary; a
    /// word-timed current line highlights its current word.
    /// (1.0.102) The look's face, scale and colours apply here
    /// too: the sung colour for the current line, the
    /// other-lines colour for the rest, the highlight colour for
    /// the word being sung.
    @ViewBuilder
    private func sheetLine(_ line: LyricLine, index: Int, synced: Bool) -> some View {
        let isCurrent = currentIndex == index
        let look = LyricsLook.shared
        let sung = look.sung(.primary)
        let dimmed = look.upcoming(.secondary.opacity(synced ? 0.6 : 1))
        let wordLit = look.highlight ?? sung
        VStack(alignment: .leading, spacing: 4) {
            if isCurrent, !line.words.isEmpty {
                HStack(spacing: 0) {
                    ForEach(Array(line.words.enumerated()), id: \.offset) { wordIndex, word in
                        let isWordCurrent = line.words.lastIndex(where: { $0.time <= player.currentTime + store.timeOffset }) == wordIndex
                        Text(store.displayText(word.text))
                            .font(look.font(size: size, weight: isWordCurrent ? .bold : .semibold))
                            .foregroundStyle(isWordCurrent ? wordLit : dimmed)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(store.displayText(line.text.isEmpty ? "♪" : line.text))
                    .font(look.font(size: size, weight: isCurrent ? .bold : .semibold))
                    .foregroundStyle(isCurrent ? sung : dimmed)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let translation = line.translation, !translation.isEmpty {
                Text(store.displayText(translation))
                    .font(look.font(size: translationSize, weight: .regular))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

// NOTE (1.0.42): the standalone lyrics page (`MusicLyricsView`) that used to live here was deleted —
// it had zero call sites (the lyrics live in the Now Playing panel, `LyricsPanelView`), and its
// "选择歌词…" button opened the editor under the candidate picker's label while no picker exists
// (Yingxia `MusicLyricsPicker` is still unported — see the 1.0.42 gap note). The editor stays
// reachable from the Now Playing "…" menu.
// (1.0.48) Restored as `LyricsSheetView` above: the large panel's lyrics button opens this sheet
// (Yingxia `MusicLyricsView`), not Now Playing.
// (1.0.102) The picker is ported now (`LyricsPickerView`, Yingxia `MusicLyricsPicker`) and the
// "Choose Lyrics…" entry in the "…" menu opens it; the editor keeps its own menu entry.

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

/// The lyrics' timing on Now Playing (Yingxia `MusicLyricsTimingBar`, `App/MusicLyricsPicker.swift:461-516`),
/// opened from the "…" menu and gone again by itself, so it never sits over the lines: the lines earlier or
/// later by half a second, kept for the song, and Reset once they moved. It goes after four seconds without
/// a press, or as soon as the lyrics are scrolled or tapped.
struct LyricsTimingBar: View {
    @ObservedObject var store: LyricsStore
    @Binding var isPresented: Bool
    /// Counts presses, so each one starts the four seconds again.
    @State private var presses = 0

    var body: some View {
        HStack(spacing: 2) {
            step("minus", label: "lyrics.later", by: -0.5)
            VStack(spacing: 1) {
                Text(L.string("lyrics.timing.title")).font(.caption2.weight(.medium)).foregroundStyle(.white.opacity(0.6))
                Text(offset).font(.subheadline.weight(.semibold)).monospacedDigit()
                    .contentTransition(.numericText(value: store.timeOffset))
            }
            .lineLimit(1)
            .frame(minWidth: 86)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(store.timeOffset == 0 ? L.string("lyrics.inSync") : offset)
            step("plus", label: "lyrics.earlier", by: 0.5)
            if store.timeOffset != 0 {
                Rectangle().fill(.white.opacity(0.2)).frame(width: 1, height: 22).padding(.horizontal, 2)
                button("arrow.counterclockwise", label: "lyrics.timeReset") { store.resetTimeOffset() }
                    .transition(.opacity.combined(with: .scale(scale: 0.6)))
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .frame(height: 52)
        .glassSurface(.regular, in: Capsule())
        .animation(.smooth(duration: 0.25), value: store.timeOffset)
        .task(id: presses) {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            withAnimation(.smooth) { isPresented = false }
        }
    }

    private var offset: String {
        store.timeOffset == 0 ? "0.0 s" : String(format: "%+.1f s", store.timeOffset)
    }

    private func step(_ symbol: String, label: String, by seconds: Double) -> some View {
        button(symbol, label: label) { store.adjustTimeOffset(by: seconds) }
    }

    private func button(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button {
            presses += 1
            action()
        } label: {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold))
                .frame(width: 42, height: 42).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L.string(label))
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
