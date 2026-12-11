import Foundation

// MARK: - Music matching (Yingxia `MusicMatching`, adapted)
//
// Decides whether two catalog entries are the same recording, and
// ranks merged search results. The rules are Yingxia's
// (`MusicMatching`, `MusicMatching.swift`, HEAD 1e1ac37), ported
// exactly: `sameRecording` returns the evidence or nil (core
// titles equal, version kinds equal, artist sets intersect, then
// durations within `max(3 s, 2%)` or matching albums); `score`
// ranks by title+artist fit with a version penalty; `rank` keeps
// catalog order on ties; `directHit` picks the one track a query
// clearly means; `merge` drops by-ID duplicates and merges the
// same recording only across disjoint platform sets. The code is
// written fresh against this plugin's `PlaylistTrack`, which
// carries one artist string where Yingxia's carries an artists
// array — the split happens in `artistNames`.
//
// Pinyin (1.0.42, Yingxia `MusicMatching.pinyin`): a query in
// pinyin ("qingtian") matches a Chinese title, via
// `StringTransform .mandarinToLatin` — no asset needed.

// MARK: - Brackets

/// Bracket characters, by scalar value (the openers and closers
/// the tag scanner treats as version-tag delimiters): ASCII
/// parens/brackets, full-width parens, and the CJK corner
/// brackets. Compared by scalar value so no literal bracket
/// character is needed in code.
enum MusicBrackets {
    static func isOpener(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x28, 0xFF08, 0x5B, 0x3010, 0x300A: return true
        default: return false
        }
    }

    static func isCloser(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x29, 0xFF09, 0x5D, 0x3011, 0x300B: return true
        default: return false
        }
    }
}

// MARK: - Version tags

/// The version words this matcher knows, in normalized form
/// (lowercase, no spaces). A title is "tagged" when one of these
/// appears in brackets or after a separator.
public enum MusicVersionTag {
    public static let known: Set<String> = [
        "live", "remix", "dj", "instrumental", "acoustic", "cover",
        "unplugged", "remaster", "remastered", "demo", "ktv",
        "伴奏", "原唱", "翻唱", "现场", "完整版", "高清", "无损",
        "女声版", "男声版", "男声", "女声", "合唱版", "钢琴版",
        "吉他版", "纯音乐", "伴奏版", "原版", "演唱会", "live版",
    ]

    /// The tags that mark a genuinely different version of a
    /// recording (a live cut, a remix, an instrumental, a cover,
    /// a different singer's take). The rest of `known` are
    /// descriptors (原唱 "original singer", 完整版, 高清, 无损):
    /// they describe the same recording and never disambiguate
    /// on their own. Used by the lyrics matcher
    /// (`MusicLyrics.swift`); `MusicMatching.sameRecording`
    /// compares version KIND sets instead (1.0.103, Yingxia
    /// `MusicMatching.sameRecording`).
    public static let strong: Set<String> = [
        "live", "remix", "dj", "instrumental", "acoustic", "cover",
        "unplugged", "remaster", "remastered", "demo", "ktv",
        "伴奏", "翻唱", "现场", "演唱会", "live版", "伴奏版",
        "纯音乐", "合唱版", "钢琴版", "吉他版",
        "女声版", "男声版", "男声", "女声",
    ]

    /// Version tags found in a title: bracketed segments and the
    /// suffix after a spaced dash are scanned; a segment counts
    /// when it contains a known tag word (a segment may carry
    /// extra words, e.g. "原唱 周杰伦"). Yingxia's rule
    /// (`MusicMatching.tags(in:)`, `MusicMatching.swift:63-77`):
    /// only bracketed parts and a dash suffix count, so "Live
    /// Forever" stays an original — and a bare "男声" in "追光者
    /// 粤语男声" is no version part at all.
    public static func tags(in title: String) -> Set<String> {
        var found = Set<String>()
        for segment in versionParts(of: title) {
            let text = folded(segment)
            for tag in known where containsWord(text, word: tag) {
                found.insert(tag)
            }
        }
        return found
    }

    /// The version kinds a query asks for: the same words,
    /// anywhere in it (Yingxia `MusicMatching.tags(inQuery:)`,
    /// `MusicMatching.swift:79`, HEAD 1e1ac37). A query has no
    /// brackets to read — "晴天 live" names the live cut — so
    /// the whole text is scanned, unlike a title, where only
    /// bracketed parts and a spaced-dash suffix count.
    public static func kinds(inQuery query: String) -> Set<MusicVersionTagKind> {
        kinds(inText: folded(query))
    }

    /// The version words a query asks for: the same words,
    /// anywhere in it (Yingxia `MusicMatching.tags(inQuery:)`,
    /// `MusicMatching.swift:79`). A query has no brackets to
    /// read — "晴天 live" names the live cut — so the whole text
    /// is scanned, unlike a title, where only bracketed parts
    /// and a spaced-dash suffix count.
    public static func tags(inQuery query: String) -> Set<String> {
        let text = folded(query)
        var found = Set<String>()
        for tag in known where containsWord(text, word: tag) {
            found.insert(tag)
        }
        return found
    }

    /// The version kinds a title names, in `MusicVersionTagKind`
    /// order — what the row's pills show (Yingxia
    /// `MusicMatching.tags(in:)`, `MusicMatching.swift:63-77`, and
    /// `MusicVersionTag.name`, `MusicModels.swift:33-44`). The
    /// pill shows the kind's name ("翻唱"), never the matched
    /// word ("男声版"); a bracketed "粤语男声" names no kind but
    /// is a version all the same, so it shows "其他版本", and a
    /// bare "男声" with no version word shows nothing.
    public static func displayKinds(in title: String) -> [MusicVersionTagKind] {
        var found = Set<MusicVersionTagKind>()
        for part in versionParts(of: title) {
            let text = folded(part)
            let known = kinds(inText: text)
            found.formUnion(known)
            // "治愈版", "粤语版", "Radio Version": a version all
            // the same, just not one with a name here (Yingxia
            // `MusicMatching.swift:71-75`).
            let lowered = text.trimmingCharacters(in: .whitespaces)
            if known.isEmpty,
               lowered.hasSuffix("版") || lowered.hasSuffix("version")
               || MusicVersionTagKind.alternateWords.contains(where: lowered.contains) {
                found.insert(.alternate)
            }
        }
        return MusicVersionTagKind.allCases.filter { found.contains($0) }
    }

    /// The version kinds the words in one version part name
    /// (Yingxia `MusicMatching.tags(inText:)`,
    /// `MusicMatching.swift:227-232`).
    private static func kinds(inText text: String) -> Set<MusicVersionTagKind> {
        var found = Set<MusicVersionTagKind>()
        for (kind, words) in MusicVersionTagKind.keywords
        where words.contains(where: { containsWord(text, word: $0) }) {
            found.insert(kind)
        }
        return found
    }

    /// A title's version parts, as Yingxia reads them
    /// (`MusicMatching.versionParts`, `MusicMatching.swift:217-225`):
    /// bracketed segments, plus the suffix after a spaced dash
    /// ("晴天 - Live"). A dash without spaces around it is part
    /// of the title, not a version marker — "冷冬旧梦—粤语男声"
    /// carries no version part.
    private static func versionParts(of title: String) -> [String] {
        var segments: [String] = []
        var current = ""
        var depth = 0
        for scalar in title.unicodeScalars {
            if MusicBrackets.isOpener(scalar) {
                if depth == 0 { current = "" }
                depth += 1
                continue
            }
            if MusicBrackets.isCloser(scalar) {
                if depth > 0 {
                    depth -= 1
                    if depth == 0 { segments.append(current) }
                }
                continue
            }
            if depth > 0 { current.unicodeScalars.append(scalar) }
        }
        if let suffix = spacedDashSuffix(of: title) { segments.append(suffix) }
        return segments
    }

    /// The text after the first spaced dash (" - ", " – ", " — "),
    /// if the title has one (Yingxia's dash suffix,
    /// `MusicMatching.swift:20`: `\s[-–—]\s(.+)$`).
    private static func spacedDashSuffix(of title: String) -> String? {
        var previous: Character?
        var index = title.startIndex
        while index < title.endIndex {
            let char = title[index]
            if char == "-" || char == "–" || char == "—",
               let prev = previous, prev.isWhitespace {
                let after = title.index(after: index)
                if after < title.endIndex, title[after].isWhitespace {
                    return String(title[title.index(after: after)...])
                }
            }
            previous = char
            index = title.index(after: index)
        }
        return nil
    }

    /// Width-folded, lowercased text with spaces kept, so
    /// multi-word keywords ("off vocal") and word boundaries
    /// still read (Yingxia `MusicMatching.tags(inText:)`,
    /// `MusicMatching.swift:228`).
    private static func folded(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.lowercased()
    }

    /// Latin keywords match whole words ("dj" not in "adjust");
    /// CJK ones match anywhere (Yingxia
    /// `MusicMatching.contains`, `MusicMatching.swift:234-243`).
    private static func containsWord(_ text: String, word: String) -> Bool {
        guard word.unicodeScalars.allSatisfy({ $0.isASCII }) else { return text.contains(word) }
        var searchRange = text.startIndex..<text.endIndex
        while let found = text.range(of: word, range: searchRange) {
            let before = text[..<found.lowerBound].last, after = text[found.upperBound...].first
            let isWordChar: (Character?) -> Bool = { $0.map { $0.isLetter && $0.isASCII || $0.isNumber } ?? false }
            if !isWordChar(before) && !isWordChar(after) { return true }
            searchRange = found.upperBound..<text.endIndex
        }
        return false
    }

    /// The title with every bracketed segment and every trailing
    /// dash segment removed - the "core title" matching compares.
    public static func stripVersion(from title: String) -> String {
        var out = ""
        var depth = 0
        for scalar in title.unicodeScalars {
            if MusicBrackets.isOpener(scalar) { depth += 1; continue }
            if MusicBrackets.isCloser(scalar) { if depth > 0 { depth -= 1 }; continue }
            if depth == 0 { out.unicodeScalars.append(scalar) }
        }
        // Drop a trailing dash segment ("晴天 - Live" -> "晴天").
        if let dash = out.indices.last(where: { out[$0] == "-" || out[$0] == "—" || out[$0] == "–" }) {
            out = String(out[..<dash])
        }
        // Removing a bracket or dash segment leaves the space that
        // stood before it ("晴天 (Live)" -> "晴天 "): trim it, or
        // the core title compares with a trailing space.
        return out.trimmingCharacters(in: .whitespaces)
    }
}

/// What sets a recording apart from the original studio version,
/// as Yingxia names it (`MusicVersionTag`,
/// `MusicModels.swift:26-45`): the seven named versions, plus
/// `alternate` for any other "…版" or "… Version". The row's
/// pills show these kinds' names — never the matched word.
public enum MusicVersionTagKind: String, CaseIterable {
    case live, instrumental, remix, cover, rerecorded, acoustic, demo, alternate

    /// Words that mark a version, matched inside brackets or
    /// after a spaced dash in titles (Yingxia
    /// `MusicMatching.keywords`, `MusicMatching.swift:7-18`).
    static let keywords: [(MusicVersionTagKind, [String])] = [
        (.live, ["live", "现场", "現場", "演唱会", "演唱會", "ライブ"]),
        (.instrumental, ["伴奏", "instrumental", "纯音乐", "純音樂", "karaoke", "off vocal", "inst."]),
        (.remix, ["remix", "dj", "mix", "加速", "减速", "減速", "降调", "升调", "sped up", "slowed", "0.8x", "0.9x", "1.1x", "1.2x"]),
        (.cover, ["翻唱", "cover", "女声版", "男声版", "女生版", "男生版", "女聲版", "男聲版", "翻自", "原唱"]),
        (.rerecorded, ["taylor's version", "taylor’s version", "重录", "重錄", "re-recorded", "rerecorded"]),
        (.acoustic, ["acoustic", "不插电", "不插電", "unplugged", "钢琴版", "鋼琴版", "吉他版", "piano version"]),
        (.demo, ["demo", "小样", "小樣"]),
    ]

    /// Words that mark an unnamed version (Yingxia
    /// `MusicMatching.alternateWords`, `MusicMatching.swift:79`).
    static let alternateWords = ["粤语", "粵語", "国语", "國語", "日语", "英文", "cantonese", "mandarin", "edit"]
}

// MARK: - Matching

public enum MusicMatching {
    /// Normalize for comparison: lowercase, full-width to half-width,
    /// version tags and bracketed text stripped, only letters and
    /// digits kept. Pure, covered by tests.
    public static func normalize(_ text: String) -> String {
        let stripped = MusicVersionTag.stripVersion(from: text)
        var folded = ""
        for scalar in stripped.unicodeScalars {
            // Full-width ASCII (U+FF01-U+FF5E) folds to half-width.
            if (0xFF01...0xFF5E).contains(scalar.value) {
                folded.unicodeScalars.append(UnicodeScalar(scalar.value - UInt32(0xFEE0))!)
            } else if scalar.value == 0x3000 {
                folded.append(" ")
            } else {
                folded.unicodeScalars.append(scalar)
            }
        }
        return folded.lowercased().unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
            .map { String($0) }.joined()
    }

    /// The title without its version parts, normalized (Yingxia
    /// `MusicMatching.baseTitle`, `MusicMatching.swift:153-165`,
    /// c7e2eba): bracketed segments and a spaced-dash suffix are
    /// removed, then the text is folded the way Yingxia's
    /// `normalize` folds it (width-folded, lowercased, letters
    /// and digits only — no version stripping, which this
    /// function already did). Falls back to the folded title
    /// when stripping leaves nothing ("(Live)" still names a
    /// title). Implemented with the same bracket scanner
    /// `MusicVersionTag` uses — not Yingxia's two regexes
    /// (`bracketed`, `dashSuffix`, `:29-31`), whose literal
    /// parentheses trip this repo's `check-project.py` paren
    /// counter — and with a *spaced*-dash cut only: Aloha's
    /// `stripVersion` also drops an unspaced dash segment, which
    /// Yingxia's `baseTitle` keeps, so this uses the fold-only
    /// helper below, not `normalize`, to stay exact.
    public static func baseTitle(_ title: String) -> String {
        var stripped = ""
        var depth = 0
        for scalar in title.unicodeScalars {
            if MusicBrackets.isOpener(scalar) { depth += 1; continue }
            if MusicBrackets.isCloser(scalar) { if depth > 0 { depth -= 1 }; continue }
            if depth == 0 { stripped.unicodeScalars.append(scalar) }
        }
        if let dash = spacedDashIndex(in: stripped) { stripped = String(stripped[..<dash]) }
        let base = foldedAlphanumerics(stripped)
        return base.isEmpty ? foldedAlphanumerics(title) : base
    }

    /// The query without version words, normalized: what should match a title and artist
    /// (Yingxia `MusicMatching.coreQuery`, `MusicMatching.swift:243-251`): every version
    /// keyword is stripped from the width-folded query, then the result is folded the way
    /// Yingxia's `normalize` folds it (`MusicMatching.swift:36-42`) — letters and digits
    /// only, with NO version stripping. That last point matters: this uses
    /// `foldedAlphanumerics`, not `normalize`, because Aloha's `normalize` also drops
    /// bracketed segments, so "晴天 (伴奏版)" would come out "晴天" here while Yingxia's
    /// reads "晴天版". Latin keywords match whole words ("dj" not in "adjust"); CJK ones
    /// match anywhere — Yingxia `contains` (`MusicMatching.swift:234-243`).
    public static func coreQuery(_ query: String) -> String {
        var text = " " + query.precomposedStringWithCompatibilityMapping.lowercased() + " "
        for (_, words) in MusicVersionTagKind.keywords {
            for word in words where containsWord(text, word: word) {
                text = text.replacingOccurrences(of: word, with: " ")
            }
        }
        return foldedAlphanumerics(text)
    }

    /// Latin keywords match whole words ("dj" not in "adjust"); CJK ones match anywhere
    /// (Yingxia `MusicMatching.contains`, `MusicMatching.swift:234-243`). Same rule as
    /// `MusicVersionTag.containsWord`, repeated here because that helper is private to
    /// the tag enum and `coreQuery` needs it.
    private static func containsWord(_ text: String, word: String) -> Bool {
        guard word.unicodeScalars.allSatisfy({ $0.isASCII }) else { return text.contains(word) }
        var searchRange = text.startIndex..<text.endIndex
        while let found = text.range(of: word, range: searchRange) {
            let before = text[..<found.lowerBound].last, after = text[found.upperBound...].first
            let isWordChar: (Character?) -> Bool = { $0.map { $0.isLetter && $0.isASCII || $0.isNumber } ?? false }
            if !isWordChar(before) && !isWordChar(after) { return true }
            searchRange = found.upperBound..<text.endIndex
        }
        return false
    }

    /// A query typed without Han characters ("xufei", "xu fei"), normalized; it can name an artist by pinyin
    /// (Yingxia `MusicMatching.latinQuery`, `MusicMatching.swift:38-40`, HEAD 1e1ac37).
    private static func latinQuery(_ normalizedQuery: String) -> Bool {
        !normalizedQuery.isEmpty && normalizedQuery.unicodeScalars.allSatisfy(\.isASCII)
    }

    /// Whether `query` (normalized) names `artist`: the whole name, or its pinyin when the query is in Latin
    /// letters (Yingxia `MusicMatching.names`, `MusicMatching.swift:43-50`, HEAD 1e1ac37). Used by
    /// `MusicCollections.rank` for the whole-artist-name case (70). The fold here is
    /// `foldedAlphanumerics` — Yingxia's `normalize`, which keeps version words; Aloha's
    /// `normalize` strips them, which would drop bracketed name parts.
    public static func names(_ query: String, artist: String, whole: Bool) -> Bool {
        let name = foldedAlphanumerics(artist)
        guard !name.isEmpty else { return false }
        func fits(_ candidate: String) -> Bool { whole ? candidate == query : candidate.contains(query) }
        if fits(name) { return true }
        guard latinQuery(query) else { return false }
        let spelled = pinyin(artist)
        guard !spelled.isEmpty else { return false }
        return fits(spelled)
    }

    /// Whether `query` (normalized) holds the artist's name, or its pinyin when typed in Latin letters
    /// (Yingxia `MusicMatching.mentions`, `MusicMatching.swift:53-61`, HEAD 1e1ac37). Used by
    /// `MusicCollections.rank` for the owner-mentioned case (40). Same fold note as `names`.
    public static func mentions(_ query: String, artist: String) -> Bool {
        let name = foldedAlphanumerics(artist)
        guard !name.isEmpty else { return false }
        if query.contains(name) { return true }
        guard latinQuery(query) else { return false }
        let spelled = pinyin(artist)
        guard spelled.count > 1 else { return false }
        return query.contains(spelled)
    }

    /// The tolerance for two durations of one recording: `max(3 s,
    /// 2%)` (Yingxia `MusicMatching.durationTolerance`,
    /// `MusicMatching.swift:168-170`, c7e2eba). Call with the
    /// longer of the two durations, as Yingxia does
    /// (`sameRecording`, `:187-191`).
    public static func durationTolerance(_ seconds: Double) -> Double { max(3, seconds * 0.02) }

    /// The start of the first spaced dash (" - ", " – ", " — ") in
    /// a title, if it has one — Yingxia's dash suffix,
    /// `MusicMatching.swift:20`: `\s[-–—]\s(.+)$`.
    private static func spacedDashIndex(in title: String) -> String.Index? {
        var previous: Character?
        var index = title.startIndex
        while index < title.endIndex {
            let char = title[index]
            if char == "-" || char == "–" || char == "—",
               let prev = previous, prev.isWhitespace {
                let after = title.index(after: index)
                if after < title.endIndex, title[after].isWhitespace { return title.index(before: index) }
            }
            previous = char
            index = title.index(after: index)
        }
        return nil
    }

    /// Width-folded, lowercased letters and digits only — Yingxia's
    /// `normalize` (`MusicMatching.swift:20-23`, HEAD 1e1ac37), without
    /// Aloha's version stripping. Used by `baseTitle`, `coreQuery`,
    /// `names`/`mentions` and `MusicCollections.rank`, all of which
    /// follow Yingxia's fold exactly. Internal (not `private`) so
    /// `MusicCollections` can use the same fold.
    static func foldedAlphanumerics(_ text: String) -> String {
        let folded = text.precomposedStringWithCompatibilityMapping.lowercased()
        return String(String.UnicodeScalarView(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
    }

    /// Pinyin fold of a string (Yingxia `MusicMatching.pinyin`,
    /// `MusicMatching.swift:27-35`): CJK characters become their
    /// toneless pinyin ("晴天" → "qingtian"), Latin text passes
    /// through unchanged. A pinyin query ("qingtian") then matches
    /// a Chinese title. Uses `StringTransform .mandarinToLatin`
    /// — no asset needed. When the transform is unavailable the
    /// input is returned unchanged, so matching degrades to the
    /// character form instead of failing.
    public static func pinyin(_ text: String) -> String {
        let latin = text.applyingTransform(.mandarinToLatin, reverse: false) ?? text
        let stripped = latin.applyingTransform(.stripDiacritics, reverse: false) ?? latin
        return stripped.lowercased().unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
            .map { String($0) }.joined()
    }

    /// Whether two tracks are the same recording — and why
    /// (Yingxia `MusicMatching.sameRecording`,
    /// `MusicMatching.swift:95-111`, HEAD 1e1ac37): the core
    /// titles must match, the version kinds must be equal (a
    /// "晴天 (Live)" is NOT the studio "晴天", even though the
    /// studio side carries no tag at all), the artist sets must
    /// intersect — an empty artist is NOT a wildcard, a nameless
    /// side cannot prove sameness — and then the durations must
    /// agree within `max(3 s, 2%)`, or, when a duration is
    /// missing, the albums must match and be non-empty. Returns
    /// the evidence ("title", "artist", "version", "duration
    /// Δ…s" / "album"), or nil when the two may not be one
    /// recording. There is no pinyin title fallback and no
    /// strong/weak tag split here: Yingxia has neither.
    public static func sameRecording(_ a: PlaylistTrack, _ b: PlaylistTrack) -> [String]? {
        guard baseTitle(a.title) == baseTitle(b.title),
              Set(MusicVersionTag.displayKinds(in: a.title)) == Set(MusicVersionTag.displayKinds(in: b.title)) else { return nil }
        let artists = Set(artistNames(a).map(foldedAlphanumerics)).subtracting([""])
        guard !artists.isDisjoint(with: artistNames(b).map(foldedAlphanumerics)) else { return nil }
        var evidence = ["title", "artist", "version"]
        if let left = a.durationSeconds, let right = b.durationSeconds {
            let gap = abs(left - right)
            guard gap <= durationTolerance(max(left, right)) else { return nil }
            evidence.append(String(format: "duration Δ%.1fs", gap))
        } else {
            guard let left = a.album.map(foldedAlphanumerics), !left.isEmpty,
                  left == b.album.map(foldedAlphanumerics) else { return nil }
            evidence.append("album")
        }
        return evidence
    }

    /// The artist names in a track, split on the separators
    /// catalogs use. Yingxia's tracks carry an artists array;
    /// Aloha's carry one string, so the split happens here
    /// ("周杰伦, 费玉清" → ["周杰伦", "费玉清"]; nil/empty →
    /// []). The names are raw — callers fold them the way
    /// Yingxia's `normalize` folds them.
    public static func artistNames(_ track: PlaylistTrack) -> [String] {
        splitArtists(track.artist)
    }

    /// The normalized artist names in an artist string, split on
    /// the separators catalogs use. "周杰伦, 费玉清" → {"周杰伦",
    /// "费玉清"}; a single name → one element; nil/empty → empty.
    public static func artistSet(_ artist: String?) -> Set<String> {
        Set(splitArtists(artist).map { normalize($0) }.filter { !$0.isEmpty })
    }

    /// Split an artist string on the separators catalogs use
    /// (、 ， , & / ; feat.), shared by `artistNames` and
    /// `artistSet`.
    private static func splitArtists(_ artist: String?) -> [String] {
        guard let artist, !artist.isEmpty else { return [] }
        let separators = CharacterSet(charactersIn: "、，,＆&/;；")
        return artist.components(separatedBy: separators)
            .flatMap { $0.components(separatedBy: " feat. ") }
            .flatMap { $0.components(separatedBy: " feat ") }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// How well a track answers a query (Yingxia
    /// `MusicMatching.score`, `MusicMatching.swift:141-160`,
    /// HEAD 1e1ac37): naming the title and an artist scores
    /// highest; a version the query did not ask for loses
    /// points, so originals come first unless asked otherwise.
    public static func score(_ track: PlaylistTrack, query: String) -> Int {
        let wanted = MusicVersionTag.kinds(inQuery: query)
        let core = coreQuery(query)
        let title = baseTitle(track.title)
        let artists = artistNames(track).map(foldedAlphanumerics).filter { !$0.isEmpty }
        var score = 0
        if !title.isEmpty, !core.isEmpty {
            if core == title { score = 100 }
            else if artists.contains(where: { core == title + $0 || core == $0 + title }) { score = 110 }
            else if core.contains(title) && artists.contains(where: { core.contains($0) }) { score = 105 }
            else if core.contains(title) { score = 60 }
            // The artist is the whole query: their songs before
            // others' with the name in the title ("XUFEIH remix").
            else if artistNames(track).contains(where: { names(core, artist: $0, whole: true) }) { score = 55 }
            else if title.contains(core) { score = 50 }
            else if artistNames(track).contains(where: { mentions(core, artist: $0) }) { score = 30 }
        }
        let tags = Set(MusicVersionTag.displayKinds(in: track.title))
        score += tags == wanted ? 20 : -15 * tags.symmetricDifference(wanted).count
        if effectiveIDs(track).count > 1 { score += 5 }
        return score
    }

    /// Best first; ties keep the catalogs' own order, which is
    /// by popularity (Yingxia `MusicMatching.rank`,
    /// `MusicMatching.swift:162-170`, HEAD 1e1ac37).
    public static func rank(_ tracks: [PlaylistTrack], query: String) -> [PlaylistTrack] {
        let scores: [Int] = tracks.map { score($0, query: query) }
        let order: [Int] = tracks.indices.sorted { (a: Int, b: Int) -> Bool in
            scores[a] == scores[b] ? a < b : scores[a] > scores[b]
        }
        return order.map { tracks[$0] }
    }

    /// An artist search's songs: those by the artist the query
    /// names, in the catalogs' order, which is by popularity.
    /// Part of a name ("Taylor" for "Taylor Swift") counts only
    /// when no artist is the whole query. A Chinese name can be
    /// typed in pinyin: "xufei" or "xu fei" finds 许飞 (Yingxia
    /// `MusicMatching.byArtist`, `MusicMatching.swift:173-181`,
    /// HEAD 1e1ac37).
    public static func byArtist(_ tracks: [PlaylistTrack], query: String) -> [PlaylistTrack] {
        let name = foldedAlphanumerics(query)
        guard !name.isEmpty else { return [] }
        let whole = tracks.filter { artistNames($0).contains { names(name, artist: $0, whole: true) } }
        return whole.isEmpty ? tracks.filter { artistNames($0).contains { names(name, artist: $0, whole: false) } } : whole
    }

    /// The one track a query clearly means, to play without
    /// asking: it names that title (and the artist, when other
    /// artists have a song of that title) and no other recording
    /// fits as well. Otherwise nil, and the viewer chooses
    /// (Yingxia `MusicMatching.directHit`,
    /// `MusicMatching.swift:183-211`, HEAD 1e1ac37). No call site
    /// uses this yet — the search view keeps its own local
    /// direct-hit logic (1.0.103); ported and tested so the
    /// view can switch to it.
    public static func directHit(_ ranked: [PlaylistTrack], query: String) -> PlaylistTrack? {
        let wanted = MusicVersionTag.kinds(inQuery: query)
        guard let top = ranked.first, Set(MusicVersionTag.displayKinds(in: top.title)) == wanted else { return nil }
        let title = baseTitle(top.title), core = coreQuery(query)
        let artists = Set(artistNames(top).map(foldedAlphanumerics)).subtracting([""])
        let namesArtist = core != title && core.contains(title) && artists.contains { core.contains($0) }
            && core.count <= title.count + (artists.map(\.count).max() ?? 0) + 2
        guard core == title || namesArtist else { return nil }
        // A title that is the whole query ("七里香周杰伦", a song
        // by someone else) is no clear hit while another result's
        // title starts or ends the query: the query may be title
        // plus artist.
        if core == title, ranked.contains(where: { other in
            let shorter = baseTitle(other.title)
            return !shorter.isEmpty && shorter != title && (core.hasPrefix(shorter) || core.hasSuffix(shorter))
        }) { return nil }
        let peers = ranked.filter { baseTitle($0.title) == title && Set(MusicVersionTag.displayKinds(in: $0.title)) == Set(MusicVersionTag.displayKinds(in: top.title)) }
        let ownPeers = peers.filter { !artists.isDisjoint(with: artistNames($0).map(foldedAlphanumerics)) }
        // Another artist's song of this title competes when the
        // query named no artist.
        if !namesArtist && ownPeers.count < peers.count { return nil }
        // The artist's own entries group by length: compilations
        // repeat the original, so the group the top result
        // belongs to must outnumber any other (an unmarked
        // remix, a re-cut).
        guard let length = top.durationSeconds else { return ownPeers.count == 1 ? top : nil }
        func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= durationTolerance(max(a, b)) }
        let timed = ownPeers.compactMap(\.durationSeconds)
        let topGroup = timed.filter { close($0, length) }.count
        let largestOther = timed.filter { !close($0, length) }.map { other in timed.filter { close($0, other) }.count }.max() ?? 0
        return topGroup > largestOther ? top : nil
    }

    /// Joins each catalog's results (Yingxia
    /// `MusicMatching.merge`, `MusicMatching.swift:113-139`,
    /// HEAD 1e1ac37): an entry already present by ID is dropped,
    /// and one that is the same recording as an entry from
    /// another catalog adds its IDs to it — but only when the
    /// two entries' platform sets are disjoint (the same
    /// catalog never merges with itself). Optional `query`
    /// ranks the merged list (Aloha's call sites keep their
    /// ranking contract).
    public static func merge(_ lists: [[PlaylistTrack]], query: String? = nil) -> [PlaylistTrack] {
        var merged: [PlaylistTrack] = []
        for list in lists {
            for track in list {
                let ids = effectiveIDs(track)
                if merged.contains(where: { existing in
                    ids.contains { effectiveIDs(existing)[$0.key] == $0.value }
                }) { continue }
                let platforms = Set(ids.keys)
                if let index = merged.firstIndex(where: {
                    Set(effectiveIDs($0).keys).isDisjoint(with: platforms) && sameRecording($0, track) != nil
                }) {
                    merged[index] = union(merged[index], track)
                } else {
                    merged.append(track)
                }
            }
        }
        if let query {
            return rank(merged, query: query)
        }
        return merged
    }

    /// A track's platform IDs, including its own source's ID
    /// (Yingxia's tracks carry `ids` plus a source; Aloha's
    /// `union` folds the source's video ID into the IDs the
    /// same way — this is that fold, shared by `merge` and
    /// `score` so both read the same IDs).
    static func effectiveIDs(_ track: PlaylistTrack) -> [MusicPlatform: String] {
        var ids = track.catalogIDs ?? [:]
        if let source = track.source, let platform = MusicPlatform(rawValue: source.rawValue) {
            ids[platform] = ids[platform] ?? track.videoId
        }
        return ids
    }

    /// Union two entries of the same recording: all platform IDs,
    /// the first non-nil duration / cover / album, the longer
    /// artist string when one side lacks one.
    public static func union(_ a: PlaylistTrack, _ b: PlaylistTrack) -> PlaylistTrack {
        var ids = effectiveIDs(a)
        for (platform, id) in effectiveIDs(b) {
            ids[platform] = ids[platform] ?? id
        }
        let artist = (a.artist ?? "").count >= (b.artist ?? "").count ? a.artist : b.artist
        return PlaylistTrack(
            videoId: a.videoId,
            title: a.title,
            artist: artist,
            durationSeconds: a.durationSeconds ?? b.durationSeconds,
            coverURLString: a.coverURLString ?? b.coverURLString,
            source: a.source,
            catalogIDs: ids.isEmpty ? nil : ids,
            album: a.album ?? b.album,
            albumIDs: mergeAlbumIDs(a.albumIDs, b.albumIDs),
            year: a.year ?? b.year,
            genre: a.genre ?? b.genre,
            language: a.language ?? b.language
        )
    }

    private static func mergeAlbumIDs(
        _ a: [MusicPlatform: String]?, _ b: [MusicPlatform: String]?
    ) -> [MusicPlatform: String]? {
        var out = a ?? [:]
        for (platform, id) in b ?? [:] { out[platform] = out[platform] ?? id }
        return out.isEmpty ? nil : out
    }
}
