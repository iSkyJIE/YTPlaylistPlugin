import Foundation
import Observation

// MARK: - Import matching (Yingxia `MusicPlaylistMatching.swift`, c7e2eba)
//
// Judging catalog search results against a playlist's song: the same
// title (simplified and traditional Chinese, width and accents
// aside), the same version (live, remix…), one of its artists (by
// name or pinyin) and about the same length. Featured artists and
// remaster notes in titles are read as what they are, not as part of
// the name.
//
// Aloha adaptations (plan §5.4): judged on `PlaylistTrack` fields
// (title / `artist` string / album / `durationSeconds` /
// `catalogIDs`), not Yingxia's `MusicTrack`. The matcher is a NEW
// actor using catalog search only, with Yingxia's tiers spelled out
// explicitly — tier 1 QQ + NetEase, tier 2 Kuwo + Migu, verified
// against Yingxia `MusicSearchModel.supplementary`
// (`MusicSearchModel.swift:88`, c7e2eba: `[.migu,.kuwo]`) and
// `defaultCatalogs` (`:114-121`: QQ, NetEase, Migu, Kuwo). Aloha's
// parallel-racing playback resolver is NOT used for matching
// (playback order ≠ import-match order; LX is never a match source).
// `MusicMatching` supplies `normalize`, `pinyin`, `baseTitle` and
// `durationTolerance`; the version-kind comparison below uses
// `MusicVersionTag.displayKinds`, the kind-level form of Yingxia's
// `MusicMatching.tags(in:)` (same keyword table, same bracket/dash
// reading — see the note on `sameVersion`).

/// How sure an import is that a catalog song is the playlist's song
/// (Yingxia `MusicImportMatchState`, `MusicPlaylistMatching.swift:5-7`, c7e2eba).
public enum MusicImportMatchState: String, Sendable, Hashable, CaseIterable {
    case pending, matched, unsure, notFound
}

/// A playlist song's match: the catalog song picked, and the others found that the listener may pick instead
/// (Yingxia `MusicImportMatch`, `MusicPlaylistMatching.swift:10-17`, c7e2eba).
public struct MusicImportMatch: Sendable, Hashable {
    public var state: MusicImportMatchState
    public var track: PlaylistTrack?
    public var candidates: [PlaylistTrack]

    public init(
        state: MusicImportMatchState, track: PlaylistTrack? = nil, candidates: [PlaylistTrack] = []
    ) {
        self.state = state
        self.track = track
        self.candidates = candidates
    }

    public static let pending = MusicImportMatch(state: .pending)
}

/// Judging catalog search results against a playlist's song: the same title (simplified and traditional Chinese, width
/// and accents aside), the same version (live, remix…), one of its artists (by name or pinyin) and about the same
/// length. Featured artists and remaster notes in titles are read as what they are, not as part of the name.
public enum MusicPlaylistMatching {

    /// How many other songs found are offered in place of the pick.
    static let alternatives = 4

    private static let featuring = try! NSRegularExpression(
        pattern:
            #"\s*[\x{28}\x{5B}（【]\s*(?:feat\.?|ft\.?|featuring|with)\s+([^\x{29}\x{5D}）】]+)[\x{29}\x{5D}）】]"#,
        options: .caseInsensitive)

    private static let trailingFeaturing = try! NSRegularExpression(
        pattern: #"\s+(?:feat\.?|ft\.?|featuring)\s+(.+)$"#, options: .caseInsensitive)

    /// Notes that name the same recording: a remaster, the album or single cut, an explicit or clean edit.
    /// Yingxia reads these with the `sameRecording` regex (`MusicPlaylistMatching.swift:56-62`, c7e2eba);
    /// the words are the same here, applied by the scanner in `stripSameRecordingNotes` instead: the
    /// verbatim regex's escaped closers trip the repo's raw-character balance check
    /// (`check-project.py` §5), the same reason Aloha's `MusicMatching` avoids Yingxia's
    /// `bracketed` / `dashSuffix` regexes.
    private static let bracketNotes = [
        "remaster", "explicit", "clean", "album version", "single version",
        "original version", "original mix", "mono", "stereo",
    ]
    private static let dashNotes = [
        "remaster", "album version", "single version", "original version",
        "original mix", "mono version", "stereo version",
    ]

    /// The title without featured artists or remaster notes, and the artists with the featured ones added.
    public static func cleaned(title: String, artists: [String]) -> (
        title: String, artists: [String]
    ) {
        var text = title
        var names = artists
        for regex in [featuring, trailingFeaturing] {
            let range = NSRange(text.startIndex..., in: text)
            for match in regex.matches(in: text, range: range).reversed() {
                if let inner = Range(match.range(at: 1), in: text) {
                    names += MusicPlaylistText.split(String(text[inner]))
                }
                if let whole = Range(match.range, in: text) { text.removeSubrange(whole) }
            }
        }
        text = stripSameRecordingNotes(text)
        text = text.trimmingCharacters(in: .whitespaces)
        var seen = Set<String>()
        names = names.filter { !$0.isEmpty && seen.insert(fold($0)).inserted }
        return (text.isEmpty ? title : text, names)
    }

    /// The title without the notes that name the same recording: a remaster, the album or single cut,
    /// an explicit or clean edit. Same words and same places as Yingxia's `sameRecording` regex
    /// (`MusicPlaylistMatching.swift:56-62`, c7e2eba): a bracketed segment — an opener (open paren, open bracket or full-width open paren),
    /// text with no closer in it, then a closer (close paren, close bracket or full-width close paren) — naming one of the bracket notes, or a
    /// spaced-dash segment at the end naming one of the dash notes. Only the last spaced dash can
    /// match the dash form: the regex's tail must reach the end with no dash after the note.
    private static func stripSameRecordingNotes(_ title: String) -> String {
        var text = title
        var searchFrom = text.startIndex
        while let open = text[searchFrom...].firstIndex(where: { isSameRecordingOpener($0) }) {
            guard
                let close = text[text.index(after: open)...].firstIndex(where: {
                    isSameRecordingCloser($0)
                })
            else { break }
            let inner = text[text.index(after: open)..<close].lowercased()
            if bracketNotes.contains(where: { inner.contains($0) }) {
                text.removeSubrange(open...close)
                searchFrom = open
            } else {
                searchFrom = text.index(after: close)
            }
        }
        var lastDash: String.Index?
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if character == "-" || character == "–" || character == "—",
                index > text.startIndex, text[text.index(before: index)].isWhitespace
            {
                let after = text.index(after: index)
                if after < text.endIndex, text[after].isWhitespace { lastDash = index }
            }
            index = text.index(after: index)
        }
        if let dash = lastDash {
            let rest = text[text.index(after: dash)...].lowercased()
            if dashNotes.contains(where: { rest.contains($0) }) {
                var cut = dash
                while cut > text.startIndex, text[text.index(before: cut)].isWhitespace {
                    cut = text.index(before: cut)
                }
                text.removeSubrange(cut...)
            }
        }
        return text
    }

    /// The openers Yingxia's `sameRecording` regex reads — open paren, open bracket, full-width open paren — by scalar value, as `MusicBrackets` does.
    private static func isSameRecordingOpener(_ character: Character) -> Bool {
        character.unicodeScalars.contains { [0x28, 0x5B, 0xFF08].contains($0.value) }
    }

    /// The closers Yingxia's `sameRecording` regex reads — close paren, close bracket, full-width close paren — by scalar value, as `MusicBrackets` does.
    private static func isSameRecordingCloser(_ character: Character) -> Bool {
        character.unicodeScalars.contains { [0x29, 0x5D, 0xFF09].contains($0.value) }
    }

    /// Letters and digits only, lowercased, without accents or width, and in simplified Chinese: "後來" and "后来" compare equal
    /// (Yingxia `fold`, `MusicPlaylistMatching.swift:99-103`, c7e2eba).
    public static func fold(_ text: String) -> String {
        foldedAlphanumerics(
            simplified(text).folding(
                options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil))
    }

    /// Width-folded, lowercased letters and digits only — Yingxia's `normalize`
    /// (`MusicMatching.swift:36-42`, c7e2eba), as `MusicMatching.baseTitle` uses it.
    private static func foldedAlphanumerics(_ text: String) -> String {
        let folded = text.precomposedStringWithCompatibilityMapping.lowercased()
        return String(
            String.UnicodeScalarView(
                folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
    }

    /// A title's name without its version parts, folded
    /// (Yingxia `baseTitle`, `MusicPlaylistMatching.swift:108-112`, c7e2eba).
    public static func baseTitle(_ title: String) -> String {
        MusicMatching.baseTitle(
            simplified(title).folding(
                options: [.diacriticInsensitive, .widthInsensitive], locale: nil))
    }

    static func simplified(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { (0x3400...0x9FFF).contains($0.value) }) else {
            return text
        }
        if let known = simplifiedCache.object(forKey: text as NSString) { return known as String }
        let value = text.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? text
        simplifiedCache.setObject(value as NSString, forKey: text as NSString)
        return value
    }

    nonisolated(unsafe) private static let simplifiedCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 4000
        return cache
    }()

    /// What to search the catalogs for: the cleaned title and the first artist.
    public static func query(for song: MusicImportSong) -> String {
        let clean = cleaned(title: song.title, artists: song.artists)
        return ([clean.title] + clean.artists.prefix(1)).joined(separator: " ").trimmingCharacters(
            in: .whitespaces)
    }

    enum Length: Equatable { case close, near, far, unknown }

    struct Verdict {
        var score: Int
        var sameTitle: Bool
        var nearTitle: Bool
        var sameArtist: Bool
        var sameVersion: Bool
        var length: Length
    }
}

extension MusicPlaylistMatching {

    /// How `candidate` compares with the song
    /// (Yingxia `verdict`, `MusicPlaylistMatching.swift:173-225`, c7e2eba).
    /// Aloha's `PlaylistTrack` carries one artist string, so the candidate's artists are split
    /// the way a typed list is; its `catalogIDs` plus its primary platform ID
    /// (`allSongIDs`) stand in for Yingxia's `candidate.ids`.
    /// `sameVersion` compares version kinds (`MusicVersionTag.displayKinds`): the kind-level form
    /// of Yingxia's `MusicMatching.tags(in:)` — the same keyword table (`MusicVersionTagKind.keywords`
    /// is Yingxia `MusicMatching.keywords`, `MusicMatching.swift:11-27`) read from the same bracketed
    /// parts and dash suffix, with the same `.alternate` inference. Word-level comparison would
    /// disagree where Yingxia does not: "Remaster" is no version kind in Yingxia's table (it is a
    /// same-recording note stripped by `cleaned`), so "Song (Remastered)" and "Song" are the same
    /// version there, and here too.
    static func verdict(
        title: String, artists: [String], album: String?, duration: Double?,
        candidate: PlaylistTrack
    ) -> Verdict {
        let source = cleaned(title: title, artists: artists)
        let found = cleaned(
            title: candidate.title, artists: MusicPlaylistText.split(candidate.artist ?? ""))
        let wanted = baseTitle(source.title)
        let got = baseTitle(found.title)
        let sameTitle = !wanted.isEmpty && wanted == got
        let shorter = min(wanted.count, got.count)
        let nearTitle = !sameTitle && shorter >= 2 && (wanted.contains(got) || got.contains(wanted))
        let sameArtist = artistsMatch(source.artists, found.artists)
        let sameVersion =
            MusicVersionTag.displayKinds(in: simplified(source.title))
            == MusicVersionTag.displayKinds(in: simplified(found.title))
        var length = Length.unknown
        if let a = duration, let b = candidate.durationSeconds {
            let gap = abs(a - b)
            let longer = max(a, b)
            length =
                gap <= MusicMatching.durationTolerance(longer)
                ? .close : gap <= max(10, longer * 0.06) ? .near : .far
        }
        var score = sameTitle ? 100 : nearTitle ? 40 : 0
        if sameArtist { score += 50 }
        score += sameVersion ? 20 : -20
        switch length {
        case .close: score += 25
        case .near: score += 5
        case .far: score -= 40
        case .unknown: break
        }
        if let album, let other = candidate.album, fold(album) == fold(other), !fold(album).isEmpty
        {
            score += 10
        }
        if candidate.allSongIDs.count > 1 { score += 3 }
        return Verdict(
            score: score, sameTitle: sameTitle, nearTitle: nearTitle, sameArtist: sameArtist,
            sameVersion: sameVersion, length: length)
    }

    /// Whether one of `wanted` is one of `found`: the same name, one inside the other, or a Latin name that is a
    /// Chinese name's pinyin ("Xu Fei" is 许飞)
    /// (Yingxia `artistsMatch`, `MusicPlaylistMatching.swift:232-256`, c7e2eba).
    /// Aloha's `MusicMatching.pinyin` returns a plain string (Latin text passes through) where Yingxia's
    /// returns nil for a name with no Han characters; the pinyin branches below only add a hit where the
    /// folded names already differ, so the answers agree.
    static func artistsMatch(_ wanted: [String], _ found: [String]) -> Bool {
        let found = found.map { ($0, fold($0)) }.filter { !$0.1.isEmpty }
        for name in wanted {
            let a = fold(name)
            guard !a.isEmpty else { continue }
            for (raw, b) in found {
                if a == b || (min(a.count, b.count) >= 2 && (a.contains(b) || b.contains(a))) {
                    return true
                }
                if isLatinQuery(a), MusicMatching.pinyin(raw) == a { return true }
                if isLatinQuery(b), MusicMatching.pinyin(name) == b { return true }
            }
        }
        return false
    }

    /// A query typed without Han characters ("xufei", "xu fei"), normalized; it can name an artist by pinyin
    /// (Yingxia `MusicMatching.latinQuery`, `MusicMatching.swift:72-76`, c7e2eba).
    private static func isLatinQuery(_ normalized: String) -> Bool {
        !normalized.isEmpty && normalized.unicodeScalars.allSatisfy(\.isASCII)
    }

    /// The best of `candidates` for the song, and how sure that is
    /// (Yingxia `judge`, `MusicPlaylistMatching.swift:261-309`, c7e2eba).
    public static func judge(_ song: MusicImportSong, candidates: [PlaylistTrack])
        -> MusicImportMatch
    {
        // "a - b" typed by hand may be "artist - song": each candidate is judged both ways.
        let readings: [(String, [String])] =
            song.unordered && !song.artists.isEmpty
            ? [(song.title, song.artists), (song.artists.joined(separator: " "), [song.title])]
            : [(song.title, song.artists)]
        var judged: [(track: PlaylistTrack, verdict: Verdict)] = []
        for candidate in candidates {
            let best = readings.map {
                verdict(
                    title: $0.0, artists: $0.1, album: song.album, duration: song.duration,
                    candidate: candidate)
            }
            .max { $0.score < $1.score }!
            guard best.sameTitle || best.nearTitle || best.sameArtist else { continue }
            judged.append((candidate, best))
        }
        // Best first; ties keep the catalogs' order, which is by popularity.
        let order = judged.indices.sorted {
            judged[$0].verdict.score == judged[$1].verdict.score
                ? $0 < $1 : judged[$0].verdict.score > judged[$1].verdict.score
        }
        let ranked = order.map { judged[$0] }
        guard let top = ranked.first else { return MusicImportMatch(state: .notFound) }
        let others = Array(ranked.dropFirst().prefix(alternatives).map(\.track))
        let v = top.verdict
        let state: MusicImportMatchState
        if v.sameTitle && v.sameVersion && v.sameArtist && v.length != .far {
            state = .matched
        } else if v.sameTitle || (v.nearTitle && v.sameArtist) {
            state = .unsure
        } else {
            return MusicImportMatch(
                state: .notFound, candidates: Array(ranked.prefix(alternatives).map(\.track)))
        }
        return MusicImportMatch(state: state, track: top.track, candidates: others)
    }
}

/// Matches a playlist's songs against the app's catalogs, gently: QQ Music and NetEase first, then Kuwo and Migu only for
/// a song those didn't settle, and never more than one search per catalog every `interval`
/// (Yingxia `MusicPlaylistMatcher`, `MusicPlaylistMatching.swift:317-432`, c7e2eba).
public actor MusicPlaylistMatcher {

    /// Catalogs searched mainly so their channels can play what the others list
    /// (Yingxia `MusicSearchModel.supplementary`, `MusicSearchModel.swift:88`, c7e2eba).
    public static let supplementary: Set<MusicPlatform> = [.migu, .kuwo]

    /// The default catalogs in Yingxia's order: QQ, NetEase, Migu, Kuwo
    /// (Yingxia `MusicSearchModel.defaultCatalogs`, `MusicSearchModel.swift:114-121`, c7e2eba).
    public static func defaultCatalogs() -> [any MusicCatalogSource] {
        [QQMusicCatalog(), NeteaseMusicCatalog(), MiguMusicCatalog(), KuwoMusicCatalog()]
    }

    let catalogs: [any MusicCatalogSource]

    let interval: Duration

    private var nextTurn: [MusicPlatform: ContinuousClock.Instant] = [:]

    public init(
        catalogs: [any MusicCatalogSource] = MusicPlaylistMatcher.defaultCatalogs(),
        interval: Duration = .milliseconds(250)
    ) {
        self.catalogs = catalogs
        self.interval = interval
    }

    /// Waits for the catalog's next free turn.
    private func turn(_ platform: MusicPlatform) async throws {
        let now = ContinuousClock.now
        let slot = max(now, nextTurn[platform] ?? now)
        nextTurn[platform] = slot + interval
        if slot > now { try await Task.sleep(until: slot, clock: .continuous) }
    }

    /// A rate limit pushes the catalog's next turns back.
    private func pause(_ platform: MusicPlatform, for delay: Duration) {
        nextTurn[platform] = max(nextTurn[platform] ?? .now, .now + delay)
    }

    public func match(_ song: MusicImportSong) async -> MusicImportMatch {
        if let track = song.track { return MusicImportMatch(state: .matched, track: track) }
        let query = MusicPlaylistMatching.query(for: song)
        guard !query.isEmpty else { return MusicImportMatch(state: .notFound) }
        let tiers: [[any MusicCatalogSource]] = [
            catalogs.filter { !Self.supplementary.contains($0.platform) },
            catalogs.filter { Self.supplementary.contains($0.platform) },
        ].filter { !$0.isEmpty }
        var lists: [[PlaylistTrack]] = []
        var best = MusicImportMatch(state: .notFound)
        for tier in tiers {
            let found = await withTaskGroup(of: (Int, [PlaylistTrack]).self) { group in
                for (index, source) in tier.enumerated() {
                    group.addTask { (index, await self.search(source, query)) }
                }
                var results = [[PlaylistTrack]](repeating: [], count: tier.count)
                for await (index, tracks) in group { results[index] = tracks }
                return results
            }
            if Task.isCancelled { return .pending }
            lists += found
            best = MusicPlaylistMatching.judge(song, candidates: MusicMatching.merge(lists))
            if best.state == .matched { return best }
        }
        return best
    }

    private func search(_ source: any MusicCatalogSource, _ query: String) async -> [PlaylistTrack]
    {
        for attempt in 0..<2 {
            do {
                try await turn(source.platform)
                return try await source.search(query, page: 1)
            } catch {
                if Task.isCancelled { return [] }
                // QQ Music answers code 2001 to quick searches now and then; a rate limit asks for a pause.
                if let error = error as? SourceError, case .rateLimited = error {
                    pause(source.platform, for: .seconds(3))
                }
                if attempt == 0 { try? await Task.sleep(for: .milliseconds(800)) }
            }
        }
        return []
    }
}

/// One import, from reading the link or list to the review: songs are matched a few at a time with progress, results
/// reach the screen in batches, and Cancel stops it with what was matched kept
/// (Yingxia `MusicPlaylistImportSession`, `MusicPlaylistMatching.swift:439-711`, c7e2eba;
/// the DEBUG-only `showForQA` is not ported, plan §4).
@MainActor @Observable public final class MusicPlaylistImportSession {

    public enum Phase: Equatable {
        case idle, reading, matching, finished
        case failed(String)
    }

    public struct Item: Identifiable, Hashable, Sendable {
        public let song: MusicImportSong
        public var match: MusicImportMatch
        /// Saved with the playlist. Matched and unsure songs start in, those not found out.
        public var included: Bool
        public var id: Int { song.id }
    }

    public private(set) var phase: Phase = .idle

    public private(set) var playlist: MusicImportedPlaylist?

    public private(set) var items: [Item] = []

    /// Songs judged so far.
    public private(set) var done = 0

    /// Matching was stopped before every song was judged.
    public private(set) var stopped = false

    private let reader: MusicPlaylistReader

    private let matcher: MusicPlaylistMatcher

    /// Ended when the page goes away and the session with it: the task holds the session only weakly.
    @ObservationIgnored nonisolated(unsafe) private var task: Task<Void, Never>?

    static let concurrency = 3

    static let flushInterval: Duration = .milliseconds(300)

    public init(
        reader: MusicPlaylistReader = MusicPlaylistReader(),
        matcher: MusicPlaylistMatcher = MusicPlaylistMatcher()
    ) {
        self.reader = reader
        self.matcher = matcher
    }

    deinit { task?.cancel() }

    public func count(_ state: MusicImportMatchState) -> Int {
        items.reduce(0) { $0 + ($1.match.state == state ? 1 : 0) }
    }

    /// The songs to save, in the playlist's order: the included matches' tracks. A matched track keeps its
    /// `catalogIDs`, so the saved (owned) playlist plays it through the normal catalog paths; nothing here
    /// refreshes against the source service (Wave 3's save step).
    public var tracksToSave: [PlaylistTrack] {
        items.compactMap { $0.included ? $0.match.track : nil }
    }

    public var isWorking: Bool { phase == .reading || phase == .matching }

    public func start(_ input: String) {
        task?.cancel()
        phase = .reading
        playlist = nil
        items = []
        done = 0
        stopped = false
        task = Task { [weak self, reader, matcher] in
            let songs: [MusicImportSong]
            do {
                let playlist = try await reader.read(input)
                guard !Task.isCancelled, let session = self else { return }
                session.playlist = playlist
                session.items = playlist.songs.map {
                    Item(song: $0, match: .pending, included: false)
                }
                session.phase = .matching
                songs = playlist.songs
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                self?.phase = .failed(error.localizedDescription)
                return
            }
            await Self.match(songs, with: matcher) { [weak self] results in
                guard let self else { return false }
                self.apply(results)
                return true
            }
            if !Task.isCancelled { self?.phase = .finished }
        }
    }

    /// Stops reading or matching. Matched songs stay for the review; songs not yet judged are left out.
    public func cancel() {
        task?.cancel()
        task = nil
        switch phase {
        case .reading: phase = .idle
        case .matching:
            stopped = true
            phase = .finished
        default: break
        }
    }

    /// Matches `songs` a few at a time, handing results over in batches; `deliver` answers false once nobody listens.
    private static func match(
        _ songs: [MusicImportSong], with matcher: MusicPlaylistMatcher,
        deliver: @MainActor ([(Int, MusicImportMatch)]) -> Bool
    ) async {
        var waiting: [(Int, MusicImportMatch)] = []
        var flushed = ContinuousClock.now
        await withTaskGroup(of: (Int, MusicImportMatch).self) { group in
            var next = 0
            func add() {
                let song = songs[next]
                next += 1
                group.addTask { (song.id, await matcher.match(song)) }
            }
            for _ in 0..<min(Self.concurrency, songs.count) { add() }
            for await result in group {
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                waiting.append(result)
                if ContinuousClock.now - flushed >= Self.flushInterval {
                    if !deliver(waiting) {
                        group.cancelAll()
                        return
                    }
                    waiting.removeAll(keepingCapacity: true)
                    flushed = .now
                }
                if next < songs.count { add() }
            }
        }
        _ = deliver(waiting.filter { $0.1.state != .pending })
    }

    /// Results reach the list a batch at a time, so a long playlist isn't redrawn for every song.
    private func apply(_ results: [(Int, MusicImportMatch)]) {
        guard !results.isEmpty else { return }
        var updated = items
        for (id, match) in results where updated.indices.contains(id) {
            updated[id].match = match
            updated[id].included = match.track != nil && match.state != .notFound
        }
        items = updated
        done += results.count
    }

    /// The listener's pick for a song: another song found, which counts as matched.
    public func choose(_ track: PlaylistTrack, for id: Int) {
        guard items.indices.contains(id) else { return }
        var match = items[id].match
        if let current = match.track, current.id != track.id {
            match.candidates.insert(current, at: 0)
        }
        match.candidates.removeAll { $0.id == track.id }
        match.track = track
        match.state = .matched
        items[id].match = match
        items[id].included = true
    }

    public func setIncluded(_ included: Bool, for id: Int) {
        guard items.indices.contains(id), items[id].match.track != nil || !included else { return }
        items[id].included = included
    }

    /// Every unsure song in or out at once.
    public func includeUnsure(_ included: Bool) {
        var updated = items
        for index in updated.indices where updated[index].match.state == .unsure {
            updated[index].included = included
        }
        items = updated
    }
}
