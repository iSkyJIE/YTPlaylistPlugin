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
// Pinyin is NOT implemented: matching by characters already works
// for CJK titles (normalize keeps CJK letters), and a pinyin table
// would be a large static asset for a marginal gain. A query in
// pinyin ("qingtian") still matches nothing - documented, not
// silently claimed.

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

    /// Version tags found in a title: bracketed segments and
    /// trailing words after "-" are scanned; a segment counts when
    /// it contains a known tag word (a segment may carry extra
    /// words, e.g. "原唱 周杰伦").
    public static func tags(in title: String) -> Set<String> {
        var found = Set<String>()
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
        // Trailing words after a dash separator.
        let tail = title.split(whereSeparator: { $0 == "-" || $0 == "—" || $0 == "–" }).last.map(String.init) ?? ""
        if !tail.isEmpty { segments.append(tail) }
        for segment in segments {
            let normalized = MusicMatching.normalize(segment)
            for tag in known where normalized.contains(tag) {
                found.insert(tag)
            }
        }
        return found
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

    /// Whether two tracks are the same recording: same core title,
    /// same (normalized) first artist, and version tags that agree.
    /// Strong tags (Live, Remix, 伴奏, 翻唱, …) must be equal on
    /// both sides — a "晴天 (Live)" is NOT the studio "晴天", even
    /// though the studio side carries no tag at all. Weak tags
    /// (原唱, 完整版, 高清, 无损) are descriptors of the same
    /// recording and never disambiguate alone. Durations within
    /// 3 s strengthen the match but are not required - catalogs
    /// often omit them.
    public static func sameRecording(_ a: PlaylistTrack, _ b: PlaylistTrack) -> Bool {
        guard normalize(a.title) == normalize(b.title),
              !normalize(a.title).isEmpty else { return false }
        let artistA = normalize(a.artist ?? "")
        let artistB = normalize(b.artist ?? "")
        guard artistA == artistB else { return false }
        let tagsA = MusicVersionTag.tags(in: a.title)
        let tagsB = MusicVersionTag.tags(in: b.title)
        if tagsA.intersection(MusicVersionTag.strong) != tagsB.intersection(MusicVersionTag.strong) { return false }
        if !tagsA.isEmpty, !tagsB.isEmpty, tagsA != tagsB { return false }
        if let da = a.durationSeconds, let db = b.durationSeconds,
           abs(da - db) > 3 {
            return false
        }
        return true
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
        let queryTags = MusicVersionTag.tags(in: query)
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
    /// ahead of it by tag agreement in `sameRecording`).
    public static func isDirectHit(_ track: PlaylistTrack, query: String) -> Bool {
        let wanted = normalize(query)
        guard !wanted.isEmpty else { return false }
        let title = normalize(track.title)
        return title == wanted || title.hasPrefix(wanted)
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
            albumIDs: mergeAlbumIDs(a.albumIDs, b.albumIDs)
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
