import Foundation

// MARK: - Music matching (Yingxia `MusicMatching`, adapted)
//
// Decides whether two catalog entries are the same recording, and
// ranks merged search results. The ideas are Yingxia's (normalize /
// version tags / sameRecording / merge / rank / directHit); the
// code is written fresh against this plugin's `PlaylistTrack`.
//
// What normalize does: lowercase, full-width to half-width,
// strip version tags and anything in brackets, keep only letters
// and digits. Two titles that differ only by " (Live)" or
// "(伴奏)" normalize to the same core title.
//
// Version tags: the bracketed or trailing words that mark a
// different version of a recording - Live, Remix, 伴奏, 原唱,
// 翻唱, DJ, Instrumental, Acoustic, Cover, 完整版, 高清, 无损,
// KTV, 女声版, 男声版. A "晴天 (Live)" and a "晴天" are NOT the
// same recording; a "晴天" with no tag and a "晴天 (原唱 周杰伦)"
// ARE (a missing tag is a wildcard - the tag only disambiguates
// when both sides carry one).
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
    /// on their own — see `MusicMatching.sameRecording`.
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

    /// Whether two tracks are the same recording: same core title,
    /// a shared artist, and version tags that agree. Yingxia
    /// (`MusicMatching.swift:95-111`) intersects the artist SETS
    /// — "周杰伦, 费玉清" and "周杰伦" are the same artists, not
    /// a mismatch — and allows durations within `max(3s, 2%)`
    /// (L91), so long tracks are not split over a fixed 3 s.
    /// Strong tags (Live, Remix, 伴奏, 翻唱, …) must be equal on
    /// both sides — a "晴天 (Live)" is NOT the studio "晴天", even
    /// though the studio side carries no tag at all. Weak tags
    /// (原唱, 完整版, 高清, 无损) are descriptors of the same
    /// recording and never disambiguate alone. Durations within
    /// tolerance strengthen the match but are not required -
    /// catalogs often omit them.
    public static func sameRecording(_ a: PlaylistTrack, _ b: PlaylistTrack) -> Bool {
        // Titles match by characters, or by pinyin fold ("晴天"
        // == "qingtian" — a catalog may romanize a title).
        let titleA = normalize(a.title)
        let titleB = normalize(b.title)
        guard !titleA.isEmpty,
              titleA == titleB || pinyin(a.title) == pinyin(b.title) else { return false }
        // Artist sets intersect: split on the separators catalogs
        // use (、 ， , & / feat. / 与 / 和) and compare normalized
        // names, so a duet listed with both artists still matches
        // a listing with one of them. An empty side is a wildcard
        // (a catalog that names no artist cannot contradict).
        let artistsA = artistSet(a.artist)
        let artistsB = artistSet(b.artist)
        if !artistsA.isEmpty, !artistsB.isEmpty, artistsA.isDisjoint(with: artistsB) { return false }
        let tagsA = MusicVersionTag.tags(in: a.title)
        let tagsB = MusicVersionTag.tags(in: b.title)
        if tagsA.intersection(MusicVersionTag.strong) != tagsB.intersection(MusicVersionTag.strong) { return false }
        if !tagsA.isEmpty, !tagsB.isEmpty, tagsA != tagsB { return false }
        if let da = a.durationSeconds, let db = b.durationSeconds,
           abs(da - db) > durationTolerance(max(da, db)) {
            return false
        }
        return true
    }

    /// The normalized artist names in an artist string, split on
    /// the separators catalogs use. "周杰伦, 费玉清" → {"周杰伦",
    /// "费玉清"}; a single name → one element; nil/empty → empty.
    public static func artistSet(_ artist: String?) -> Set<String> {
        guard let artist, !artist.isEmpty else { return [] }
        let separators = CharacterSet(charactersIn: "、，,＆&/;；")
        let parts = artist.components(separatedBy: separators)
            .flatMap { $0.components(separatedBy: " feat. ") }
            .flatMap { $0.components(separatedBy: " feat ") }
            .map { normalize($0) }
            .filter { !$0.isEmpty }
        return Set(parts)
    }

    /// Rank merged results for a query: an exact (direct) hit first
    /// (normalized query equals normalized title, or the title
    /// starts with it), then platform order, then entries that carry
    /// a duration and a cover. Pure, covered by tests.
    public static func rank(_ tracks: [PlaylistTrack], query: String) -> [PlaylistTrack] {
        let wanted = normalize(query)
        let platformOrder: [PlaylistSource: Int] = [
            .qq: 0, .netease: 1, .migu: 2, .kuwo: 3, .ext: 4,
            .spotify: 5, .youtube: 6,
        ]
        let queryTags = MusicVersionTag.tags(inQuery: query)
        return tracks.enumerated().sorted { lhs, rhs in
            let a = lhs.element, b = rhs.element
            let aHit = isDirectHit(a, query: wanted)
            let bHit = isDirectHit(b, query: wanted)
            if aHit != bHit { return aHit }
            // Tag agreement with the query: a query for "晴天"
            // prefers the plain "晴天" over "晴天 (Live)" (the
            // live cut is a direct hit too, once its tag is
            // stripped), and a query for "晴天 Live" prefers the
            // live cut. More of the query's tags first, then
            // fewer extra tags.
            let aTags = MusicVersionTag.tags(in: a.title)
            let bTags = MusicVersionTag.tags(in: b.title)
            let aMatch = aTags.intersection(queryTags).count
            let bMatch = bTags.intersection(queryTags).count
            if aMatch != bMatch { return aMatch > bMatch }
            let aExtra = aTags.subtracting(queryTags).count
            let bExtra = bTags.subtracting(queryTags).count
            if aExtra != bExtra { return aExtra < bExtra }
            let aPlatform = platformOrder[a.effectiveSource] ?? 9
            let bPlatform = platformOrder[b.effectiveSource] ?? 9
            if aPlatform != bPlatform { return aPlatform < bPlatform }
            let aComplete = (a.durationSeconds != nil ? 1 : 0) + (a.coverURLString != nil ? 1 : 0)
            let bComplete = (b.durationSeconds != nil ? 1 : 0) + (b.coverURLString != nil ? 1 : 0)
            if aComplete != bComplete { return aComplete > bComplete }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    /// Whether a track is the query's direct hit: normalized title
    /// equals the normalized query, or starts with it (the query
    /// "晴天" hits "晴天 (Live)" too, but the plain "晴天" ranks
    /// ahead of it by tag agreement in `sameRecording`). A pinyin
    /// query ("qingtian") hits the same way, via the pinyin fold.
    public static func isDirectHit(_ track: PlaylistTrack, query: String) -> Bool {
        let wanted = normalize(query)
        guard !wanted.isEmpty else { return false }
        let title = normalize(track.title)
        if title == wanted || title.hasPrefix(wanted) { return true }
        // Pinyin: a Latin query matches a CJK title through its
        // pinyin fold ("qingtian" hits "晴天"). No early-out when
        // the query is already pinyin — the title still needs
        // its own pinyin fold compared.
        let titlePinyin = pinyin(track.title)
        let wantedPinyin = pinyin(query)
        return titlePinyin == wantedPinyin || titlePinyin.hasPrefix(wantedPinyin)
    }

    /// Merge per-catalog result lists: the same recording found on
    /// several catalogs shows once, with the union of its platform
    /// IDs (so the resolver can try every channel for it); the
    /// first list's entry wins the display fields, filled in from
    /// later entries when it lacks a duration or cover. Optional
    /// `query` ranks the merged list (direct hits first). Pure,
    /// covered by tests.
    public static func merge(_ lists: [[PlaylistTrack]], query: String? = nil) -> [PlaylistTrack] {
        var out: [PlaylistTrack] = []
        for list in lists {
            for track in list {
                if let index = out.firstIndex(where: { sameRecording($0, track) }) {
                    out[index] = union(out[index], track)
                } else {
                    out.append(track)
                }
            }
        }
        if let query {
            return rank(out, query: query)
        }
        return out
    }

    /// Union two entries of the same recording: all platform IDs,
    /// the first non-nil duration / cover / album, the longer
    /// artist string when one side lacks one.
    public static func union(_ a: PlaylistTrack, _ b: PlaylistTrack) -> PlaylistTrack {
        var ids = a.catalogIDs ?? [:]
        for (platform, id) in b.catalogIDs ?? [:] {
            ids[platform] = ids[platform] ?? id
        }
        if let source = b.source, let platform = MusicPlatform(rawValue: source.rawValue) {
            ids[platform] = ids[platform] ?? b.videoId
        }
        if let source = a.source, let platform = MusicPlatform(rawValue: source.rawValue) {
            ids[platform] = ids[platform] ?? a.videoId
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
