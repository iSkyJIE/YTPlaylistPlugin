import Foundation

// MARK: - Lyrics appearance (Yingxia `MusicLyricsAppearance` /
// `MusicLyricsLook`, adapted)
//
// How lyrics look in every player style: the face, the size, the
// colours of the line being sung, of the other lines and of the
// word-by-word sweep, the room between lines, and whether one-
// and two-line views show the next line. Every value left at its
// default keeps each style's own look; a colour that is nil is
// the style's own. Ported from
// `Sources/TVCore/MusicLyricsAppearance.swift:64-72` (the struct
// itself) and `App/MusicLyricsLook.swift:120-146` (the look's
// `sung` / `upcoming` / `highlight` readers). Keys are Aloha's
// `aloha.`-namespaced versions of Yingxia's
// (`musicLyricsFont`, `lyricsFontSize`, `musicLyricsLineSpacing`,
// `musicLyricsSungColor`, `musicLyricsUpcomingColor`,
// `musicLyricsHighlightColor`, `musicLyricsNextLine`).

/// A colour the listener picked for the lyrics, kept as
/// `#RRGGBBAA` (Yingxia `MusicLyricsColor`,
/// `Sources/TVCore/MusicLyricsAppearance.swift:8-48`).
public struct MusicLyricsColor: Hashable, Sendable, Codable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        func clamp(_ value: Double) -> Double { value.isFinite ? min(1, max(0, value)) : 0 }
        self.red = clamp(red); self.green = clamp(green); self.blue = clamp(blue); self.alpha = clamp(alpha)
    }

    /// `#RGB`, `#RRGGBB` or `#RRGGBBAA`, with or without the `#`;
    /// nil for anything else.
    public init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        if text.count == 3 { text = text.map { "\($0)\($0)" }.joined() }
        if text.count == 6 { text += "FF" }
        guard text.count == 8, text.allSatisfy(\.isHexDigit), let value = UInt32(text, radix: 16) else { return nil }
        self.init(red: Double(value >> 24 & 0xFF) / 255, green: Double(value >> 16 & 0xFF) / 255,
                  blue: Double(value >> 8 & 0xFF) / 255, alpha: Double(value & 0xFF) / 255)
    }

    public var hex: String {
        func byte(_ value: Double) -> Int { Int((value * 255).rounded()) }
        return String(format: "#%02X%02X%02X%02X", byte(red), byte(green), byte(blue), byte(alpha))
    }

    /// Choices for a screen without a colour well (Apple TV), and
    /// quick picks elsewhere (Yingxia's ten presets, verbatim).
    public static let presets: [MusicLyricsColor] = [
        "#FFFFFFFF", "#FFD60AFF", "#FF9F0AFF", "#FF6FA8FF", "#FF453AFF", "#BF5AF2FF", "#64D2FFFF", "#30D158FF", "#8E8E93FF", "#1C1C1EFF",
    ].compactMap(MusicLyricsColor.init(hex:))
}

/// How lyrics look in every player style (Yingxia
/// `MusicLyricsAppearance`,
/// `Sources/TVCore/MusicLyricsAppearance.swift:56-127`).
public struct MusicLyricsAppearance: Equatable, Sendable, Codable {
    public static let fontKey = "aloha.musicLyricsFont"
    /// The text size setting from #2888 (a scale of each view's
    /// own sizes), kept under its old key (Yingxia's
    /// `lyricsFontSize`, namespaced here under `aloha.`).
    public static let scaleKey = "aloha.lyricsFontSize"
    public static let spacingKey = "aloha.musicLyricsLineSpacing"
    public static let sungColorKey = "aloha.musicLyricsSungColor"
    public static let upcomingColorKey = "aloha.musicLyricsUpcomingColor"
    public static let highlightColorKey = "aloha.musicLyricsHighlightColor"
    public static let nextLineKey = "aloha.musicLyricsNextLine"
    public static var keys: [String] { [fontKey, scaleKey, spacingKey, sungColorKey, upcomingColorKey, highlightColorKey, nextLineKey] }

    public static let standardScale = 1.0
    public static let scales = [0.7, 0.8, 0.9, 1.0, 1.15, 1.3, 1.5, 1.75, 2.0]
    public static let spacings = [0.6, 0.8, 1.0, 1.25, 1.5, 2.0]

    /// A `LyricsFace` raw value; empty for the style's own face.
    public var font: String
    public var scale: Double
    /// A multiple of each view's own room between lines.
    public var lineSpacing: Double
    public var sungColor: MusicLyricsColor?
    public var upcomingColor: MusicLyricsColor?
    /// The words already sung in a word-timed line, and the sweep
    /// across the word being sung; nil follows the sung colour.
    public var highlightColor: MusicLyricsColor?
    public var showsNextLine: Bool

    public init(font: String = "", scale: Double = Self.standardScale, lineSpacing: Double = 1, sungColor: MusicLyricsColor? = nil,
                upcomingColor: MusicLyricsColor? = nil, highlightColor: MusicLyricsColor? = nil, showsNextLine: Bool = false) {
        self.font = font
        self.scale = Self.clamped(scale, 0.5...2.5, fallback: Self.standardScale)
        self.lineSpacing = Self.clamped(lineSpacing, 0.3...3, fallback: 1)
        self.sungColor = sungColor
        self.upcomingColor = upcomingColor
        self.highlightColor = highlightColor
        self.showsNextLine = showsNextLine
    }

    public static let standard = MusicLyricsAppearance()
    public var isStandard: Bool { self == .standard }
    /// Only the colours and face are the style's own; size and
    /// spacing may still differ.
    public var hasCustomColors: Bool { sungColor != nil || upcomingColor != nil || highlightColor != nil }

    public static func load(_ defaults: UserDefaults = .standard) -> Self {
        func color(_ key: String) -> MusicLyricsColor? { defaults.string(forKey: key).flatMap(MusicLyricsColor.init(hex:)) }
        func number(_ key: String, _ fallback: Double) -> Double {
            defaults.object(forKey: key) == nil ? fallback : defaults.double(forKey: key)
        }
        return Self(font: defaults.string(forKey: fontKey) ?? "", scale: number(scaleKey, standardScale),
                    lineSpacing: number(spacingKey, 1), sungColor: color(sungColorKey), upcomingColor: color(upcomingColorKey),
                    highlightColor: color(highlightColorKey), showsNextLine: defaults.bool(forKey: nextLineKey))
    }

    /// Writes only what differs from the default and removes the
    /// rest, so a reset leaves no keys behind.
    public func save(_ defaults: UserDefaults = .standard) {
        func put(_ key: String, _ value: Any?) {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        put(Self.fontKey, font.isEmpty ? nil : font)
        put(Self.scaleKey, scale == Self.standardScale ? nil : scale)
        put(Self.spacingKey, lineSpacing == 1 ? nil : lineSpacing)
        put(Self.sungColorKey, sungColor?.hex)
        put(Self.upcomingColorKey, upcomingColor?.hex)
        put(Self.highlightColorKey, highlightColor?.hex)
        put(Self.nextLineKey, showsNextLine ? true : nil)
    }

    private static func clamped(_ value: Double, _ range: ClosedRange<Double>, fallback: Double) -> Double {
        value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
    }
}

/// The floating-lyrics toggles (Yingxia
/// `MusicFloatingLyricsSettings`,
/// `Sources/TVCore/MusicLyricsAppearance.swift:129-155`).
/// Rows only in 1.0.102: the Picture in Picture subsystem itself
/// is 1.0.107, so nothing consumes these yet — they only persist.
public struct MusicFloatingLyricsSettings: Equatable, Sendable, Codable {
    public static let enabledKey = "aloha.musicFloatingLyrics"
    public static let twoLinesKey = "aloha.musicFloatingLyricsTwoLines"
    public var enabled: Bool
    /// The next line under the one being sung.
    public var twoLines: Bool

    public init(enabled: Bool = false, twoLines: Bool = true) {
        self.enabled = enabled
        self.twoLines = twoLines
    }

    public static func load(_ defaults: UserDefaults = .standard) -> Self {
        Self(enabled: defaults.bool(forKey: enabledKey),
             twoLines: defaults.object(forKey: twoLinesKey) == nil ? true : defaults.bool(forKey: twoLinesKey))
    }

    public func save(_ defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: Self.enabledKey)
        defaults.set(twoLines, forKey: Self.twoLinesKey)
    }
}

extension Lyrics {
    /// The line worth showing under `index` as the one coming
    /// next (Yingxia `MusicLyrics.nextLine(after:)`,
    /// `Sources/TVCore/MusicLyricsAppearance.swift:158-172`):
    /// the next line with words, skipping blank breaks and lines
    /// sung at the same time as this one. Before the first line
    /// it is the first line; lyrics without times have no next
    /// line. Adaptation: Aloha's lines carry no background-voice
    /// flag (`isBackground`), so only blank and same-time lines
    /// are skipped.
    public func nextLine(after index: Int?) -> Int? {
        guard synced, !lines.isEmpty else { return nil }
        let start = index.map { $0 + 1 } ?? 0
        let after = index.flatMap { lines.indices.contains($0) ? lines[$0].time : nil }
        guard start < lines.count else { return nil }
        return (start..<lines.count).first { candidate in
            let line = lines[candidate]
            guard !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            if let after, line.time <= after { return false }
            return true
        }
    }

    /// What a one- or two-line view shows: the line being sung
    /// and, when asked for, the next one (Yingxia
    /// `MusicLyrics.preview(current:showsNext:)`).
    public func preview(current: Int?, showsNext: Bool) -> (current: Int?, next: Int?) {
        let shown = current.flatMap { lines.indices.contains($0) && !lines[$0].text.trimmingCharacters(in: .whitespaces).isEmpty ? $0 : nil }
        return (shown, showsNext ? nextLine(after: current) : nil)
    }
}
