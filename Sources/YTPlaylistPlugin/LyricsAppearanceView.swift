import CoreText
import SwiftUI
import UIKit
import AVKit

// MARK: - Lyrics appearance (1.0.102, Yingxia `MusicLyricsLook` /
// `MusicLyricsSettingsView`, adapted)
//
// The listener's lyrics options, read by every lyrics view: one
// copy, so a change in Music Settings shows at once in whatever
// is on screen, including the preview beside it. Saved as it
// changes (Yingxia `App/MusicLyricsLook.swift:105-118`).
// Adaptation: Yingxia's faces are the system face, rounded, and
// the book faces the novel reader offers (Songti, Kaiti, a font
// file added in Novels, downloaded from Apple on first use —
// `MusicLyricsFace`, `App/MusicLyricsLook.swift:13-77`). Aloha
// has no novel reader and no downloadable fonts, so only Default
// and Rounded are offered here; Songti / Kaiti / My Font have no
// source to come from and are left out, not substituted.

/// The faces lyrics can be set in (Yingxia `MusicLyricsFace`,
/// reduced to what Aloha can render: the system face and the
/// rounded system face).
enum LyricsFace: String, CaseIterable, Identifiable {
    case standard = ""
    case rounded

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: return L.string("lyrics.font.default")
        case .rounded: return L.string("lyrics.font.rounded")
        }
    }

    func font(size: CGFloat, weight: Font.Weight) -> Font {
        switch self {
        case .standard: return .system(size: size, weight: weight)
        case .rounded: return .system(size: size, weight: weight, design: .rounded)
        }
    }

    /// The face for the floating-lyrics card, which CoreText draws
    /// (`MusicPictureLyrics.draw`): always the bold weight
    /// (Yingxia `MusicLyricsFace.boldFont`, `App/MusicLyricsLook.swift:56-73`,
    /// reduced to the two faces Aloha offers — the book faces have
    /// no source here, as above).
    func boldFont(size: CGFloat) -> CTFont {
        switch self {
        case .standard:
            CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        case .rounded:
            platformFont(size: size, bold: true) as CTFont
        }
    }

    private func platformFont(size: CGFloat, bold: Bool) -> UIFont {
        let system = UIFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
        guard self == .rounded, let rounded = system.fontDescriptor.withDesign(.rounded) else { return system }
        return UIFont(descriptor: rounded, size: size)
    }
}

extension Color {
    init(_ color: MusicLyricsColor) {
        self.init(.sRGB, red: color.red, green: color.green, blue: color.blue, opacity: color.alpha)
    }
}

extension MusicLyricsColor {
    /// The colour a colour well picked, in sRGB (Yingxia
    /// `MusicLyricsColor.init(_:)`,
    /// `App/MusicLyricsLook.swift:90-99`).
    init?(_ color: Color) {
        let resolved = color.resolve(in: EnvironmentValues())
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let converted = resolved.cgColor.converted(to: space, intent: .defaultIntent, options: nil),
              let parts = converted.components, parts.count >= 3 else { return nil }
        self.init(red: Double(parts[0]), green: Double(parts[1]), blue: Double(parts[2]), alpha: Double(converted.alpha))
    }
}

/// The listener's lyrics options, read by every lyrics view
/// (Yingxia `MusicLyricsLook`,
/// `App/MusicLyricsLook.swift:105-146`).
@MainActor @Observable final class LyricsLook {
    static let shared = LyricsLook()

    var appearance: MusicLyricsAppearance {
        didSet {
            guard appearance != oldValue else { return }
            appearance.save()
        }
    }
    /// Floating Lyrics toggles (G5, Yingxia
    /// `MusicFloatingLyricsSettings`). Rows only in 1.0.102; the
    /// Picture in Picture subsystem consuming them is 1.0.107
    /// (`MusicPictureLyrics`).
    var floating: MusicFloatingLyricsSettings {
        didSet { if floating != oldValue { floating.save() } }
    }

    private init() {
        appearance = .load()
        floating = .load()
    }

    var face: LyricsFace {
        LyricsFace(rawValue: appearance.font) ?? .standard
    }

    var scale: CGFloat { CGFloat(appearance.scale) }
    var lineSpacing: CGFloat { CGFloat(appearance.lineSpacing) }
    var showsNextLine: Bool { appearance.showsNextLine }

    /// The face at `size` (already scaled), the style's own
    /// system face by default.
    func font(size: CGFloat, weight: Font.Weight) -> Font {
        face.font(size: size, weight: weight)
    }

    /// The line being sung: the listener's colour, or the style's own.
    func sung(_ style: Color) -> Color { appearance.sungColor.map(Color.init) ?? style }
    /// The other lines: the listener's colour, or the style's own.
    func upcoming(_ style: Color) -> Color { appearance.upcomingColor.map(Color.init) ?? style }
    /// The listener's word-by-word colour, if any (nil sweeps in
    /// the sung colour, as before).
    var highlight: Color? { appearance.highlightColor.map(Color.init) }
    /// The listener's colour for the other lines, if any.
    var upcomingOverride: Color? { appearance.upcomingColor.map(Color.init) }
}

// MARK: - Lyrics appearance page

/// Music Settings › Lyrics: how lyrics look in every player
/// style (#4604, #5176), with a preview that follows each
/// change; Show Next Line (#4848); and Floating Lyrics (#5169).
/// Every option left alone keeps each style's own look (Yingxia
/// `MusicLyricsSettingsView`,
/// `App/MusicLyricsSettings.swift:9-100,196-235`).
struct LyricsAppearanceView: View {
    /// The settings store when opened from Settings (glass
    /// cards + theme canvas, observing live); nil from Now
    /// Playing, which stays plain (1.0.128 explicit threading).
    var settingsStore: PluginSettingsStore? = nil
    var body: some View {
        let look = LyricsLook.shared
        Form {
            Group {
            Section {
                LyricsLookPreview()
                    .frame(height: 210)
                    .listRowInsets(EdgeInsets())
                    .accessibilityIdentifier("music.lyricsLook.preview")
            } footer: {
                Text(L.string("lyrics.appearance.previewNote"))
            }
            Section {
                Picker(L.string("lyrics.font"), selection: Binding(
                    get: { look.appearance.font },
                    set: { look.appearance.font = $0 }
                )) {
                    ForEach(LyricsFace.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .accessibilityIdentifier("music.lyricsLook.font")
                Picker(L.string("lyrics.textSize"), selection: Binding(
                    get: { look.appearance.scale },
                    set: { look.appearance.scale = $0 }
                )) {
                    ForEach(Self.withCurrent(MusicLyricsAppearance.scales, look.appearance.scale), id: \.self) {
                        Text(Self.scaleTitle($0)).tag($0)
                    }
                }
                .accessibilityIdentifier("music.lyricsLook.size")
                Picker(L.string("lyrics.lineSpacing"), selection: Binding(
                    get: { look.appearance.lineSpacing },
                    set: { look.appearance.lineSpacing = $0 }
                )) {
                    ForEach(Self.withCurrent(MusicLyricsAppearance.spacings, look.appearance.lineSpacing), id: \.self) {
                        Text(Self.scaleTitle($0)).tag($0)
                    }
                }
                .accessibilityIdentifier("music.lyricsLook.spacing")
                colorRow(L.string("lyrics.sungColor"), \.sungColor, style: .white, id: "sung")
                colorRow(L.string("lyrics.upcomingColor"), \.upcomingColor, style: .white.opacity(0.32), id: "upcoming")
                colorRow(L.string("lyrics.highlightColor"), \.highlightColor,
                         style: Color(look.appearance.sungColor ?? MusicLyricsColor(red: 1, green: 1, blue: 1)), id: "highlight")
                if !look.appearance.isStandard {
                    Button(L.string("lyrics.resetLook")) {
                        withAnimation(.smooth) { look.appearance = .standard }
                    }
                    .accessibilityIdentifier("music.lyricsLook.reset")
                }
            } header: {
                Text(L.string("lyrics.appearance.title"))
            } footer: {
                Text(Self.colorNote)
            }
            Section {
                Toggle(L.string("lyrics.showNextLine"), isOn: Binding(
                    get: { look.appearance.showsNextLine },
                    set: { look.appearance.showsNextLine = $0 }
                ))
                                .accessibilityIdentifier("music.lyricsLook.nextLine")
            } footer: {
                Text(L.string("lyrics.showNextLine.note"))
            }
            LyricsFloatingSection()
            }
            .settingsGlassRows(store: settingsStore)
        }
        // (1.0.118) Glass cards on the theme canvas when opened
        // from Settings; plain from Now Playing (no theme in the
        // environment there, forced dark).
        .settingsGlassPage(store: settingsStore)
        .navigationTitle(L.string("lyrics.title"))
        .navigationBarTitleDisplayMode(.inline)
    }

    static var colorNote: String {
        L.string("lyrics.colorNote")
    }

    /// "70%" … "200%" (Yingxia `MusicLyricsStyle.title`,
    /// `App/MusicPlayerViews.swift:271-276`).
    static func scaleTitle(_ scale: Double) -> String { "\(Int((scale * 100).rounded()))%" }

    /// The listed values, and the saved one if it isn't among
    /// them, so a picker never shows blank (Yingxia
    /// `MusicLyricsSettingsView.withCurrent`,
    /// `App/MusicLyricsSettings.swift:118-121`).
    private static func withCurrent(_ values: [Double], _ current: Double) -> [Double] {
        values.contains(current) ? values : (values + [current]).sorted()
    }

    private func colorRow(_ title: String, _ key: WritableKeyPath<MusicLyricsAppearance, MusicLyricsColor?>,
                          style: Color, id: String) -> some View {
        let look = LyricsLook.shared
        let current = look.appearance[keyPath: key]
        return HStack(spacing: 12) {
            ColorPicker(selection: Binding(get: { current.map(Color.init) ?? style },
                                           set: { look.appearance[keyPath: key] = MusicLyricsColor($0) }),
                        supportsOpacity: true) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(current == nil ? L.string("lyrics.color.default") : Self.name(current!))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("music.lyricsLook.color." + id)
            if current != nil {
                Button(L.string("lyrics.color.default")) { look.appearance[keyPath: key] = nil }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("music.lyricsLook.color." + id + ".default")
            }
        }
    }

    /// A preset's name, or its hex value (Yingxia
    /// `MusicLyricsSettingsView.name`,
    /// `App/MusicLyricsSettings.swift:167-173`).
    static func name(_ color: MusicLyricsColor) -> String {
        let names = ["lyrics.color.white", "lyrics.color.yellow", "lyrics.color.orange", "lyrics.color.pink",
                     "lyrics.color.red", "lyrics.color.purple", "lyrics.color.blue", "lyrics.color.green",
                     "lyrics.color.gray", "lyrics.color.black"].map(L.string)
        if let index = MusicLyricsColor.presets.firstIndex(of: color), names.indices.contains(index) { return names[index] }
        return String(color.hex.dropLast(color.alpha >= 1 ? 2 : 0))
    }
}

/// Floating Lyrics (Yingxia `MusicFloatingLyricsSection`,
/// `App/MusicLyricsSettings.swift:196-235`): a window over other
/// apps on the Mac; Picture in Picture on iPhone and iPad. Rows
/// only in 1.0.102; the PiP subsystem consuming them is 1.0.107
/// (`MusicPictureLyrics`).
/// (The "Lock Floating Lyrics" row is macOS-only in Yingxia and
/// has no iOS source, so it is not here.)
struct LyricsFloatingSection: View {
    var body: some View {
        let look = LyricsLook.shared
        Section {
            Toggle(L.string("lyrics.floating"), isOn: Binding(
                get: { look.floating.enabled },
                set: { look.floating.enabled = $0 }
            ))
                        .accessibilityIdentifier("music.floatingLyrics")
            .disabled(!AVPictureInPictureController.isPictureInPictureSupported())
            if look.floating.enabled {
                Toggle(L.string("lyrics.floating.twoLines"), isOn: Binding(
                    get: { look.floating.twoLines },
                    set: { look.floating.twoLines = $0 }
                ))
                                .accessibilityIdentifier("music.floatingLyrics.twoLines")
            }
        } header: {
            Text(L.string("lyrics.floating"))
        } footer: {
            if AVPictureInPictureController.isPictureInPictureSupported() {
                Text(L.string("lyrics.floating.note"))
            } else {
                Text(L.string("lyrics.floating.unsupported"))
            }
        }
    }
}

/// Three lines as Standard's Now Playing shows them, the middle
/// one sung word by word, in the listener's face, size, spacing
/// and colours. It loops while on screen; with Reduce Motion it
/// holds the line half sung (Yingxia `MusicLyricsPreview`,
/// `App/MusicLyricsSettings.swift:237-262` at 4455b65; the
/// word-timed preview lines are Yingxia `MusicLyrics.preview`,
/// `Sources/TVCore/MusicLyricsAppearance.swift:205-218`).
struct LyricsLookPreview: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var lines: [String] {
        [L.string("lyrics.preview.line1"), L.string("lyrics.preview.line2"), L.string("lyrics.preview.line3")]
    }
    /// The middle line sung word by word over the first 80% of
    /// three seconds, character by character for text without
    /// spaces (Yingxia `MusicLyrics.preview`).
    private var sungLine: LyricLine {
        let text = lines[1]
        let parts = text.components(separatedBy: " ")
        let pieces = parts.count > 1 ? parts.enumerated().map { $0.offset < parts.count - 1 ? $0.element + " " : $0.element }
            : text.map(String.init)
        let step = 3 * 0.8 / Double(max(1, pieces.count))
        let words = pieces.enumerated().map { offset, piece in
            LyricWord(time: Double(offset) * step, endTime: Double(offset + 1) * step, text: piece)
        }
        return LyricLine(time: 0, text: text, endTime: 3, words: words)
    }

    var body: some View {
        let look = LyricsLook.shared
        let base: CGFloat = 22
        let size = base * look.scale
        let lit = look.sung(.white), rest = look.upcoming(.white.opacity(0.32))
        GeometryReader { proxy in
            let width = max(1, proxy.size.width - 40)
            VStack(alignment: .leading, spacing: size * 0.8 * look.lineSpacing) {
                Text(lines[0]).font(look.font(size: size, weight: .bold)).foregroundStyle(rest)
                LyricsPreviewLine(line: sungLine, size: size, width: width, lit: lit,
                                  highlight: look.highlight, reduceMotion: reduceMotion, faceKey: look.appearance.font,
                                  font: look.face == .standard ? nil : look.face.boldFont(size: size))
                Text(lines[2]).font(look.font(size: size, weight: .bold)).foregroundStyle(rest)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .padding(.horizontal, 20)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
        }
        .background(LinearGradient(colors: [Color(red: 0.16, green: 0.2, blue: 0.32), Color(red: 0.05, green: 0.06, blue: 0.1)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(.rect(cornerRadius: 12))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L.string("lyrics.preview"))
    }
}

/// The preview's sung line: the same CoreText sweep as Now
/// Playing, on a three-second loop of its own (Yingxia
/// `MusicLyricsPreviewLine`,
/// `App/MusicLyricsSettings.swift:264-290`).
private struct LyricsPreviewLine: View {
    let line: LyricLine
    let size: CGFloat
    let width: CGFloat
    let lit: Color
    let highlight: Color?
    let reduceMotion: Bool
    let faceKey: String
    let font: CTFont?
    @State private var start = Date()

    var body: some View {
        let drawing = LyricsPreviewDrawing(line: line, fontSize: size, width: width, font: font)
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion)) { context in
            let elapsed = context.date.timeIntervalSince(start).truncatingRemainder(dividingBy: 3.6)
            let time = reduceMotion ? line.time + 1.2 : line.time + min(elapsed, 3)
            Canvas { canvas, _ in
                let color = lit.resolve(in: canvas.environment).cgColor
                let sweep = highlight?.resolve(in: canvas.environment).cgColor
                canvas.withCGContext { cg in
                    drawing.draw(in: cg, time: time, color: color, sweep: sweep, reduceMotion: reduceMotion)
                }
            }
        }
        .frame(width: width, height: drawing.height, alignment: .leading)
        .id(faceKey)
    }
}

/// CoreText shapes the complete line before it is clipped into
/// words, so kerning, fallback fonts, bidirectional text and
/// natural wrapping survive; a word that wraps advances through
/// both visual rows in order. The preview's copy of Yingxia
/// `MusicLyricDrawing` (`App/MusicWordLyrics.swift:181-382`),
/// leading-aligned only, as the preview is.
private struct LyricsPreviewDrawing {
    private struct Row {
        var line: CTLine
        var top: CGFloat
        var x: CGFloat
        var ascent: CGFloat
        var descent: CGFloat
    }
    private struct Fragment {
        var row: Int
        var word: Int
        var run: CTRun
        var glyphRange: CFRange
        var x: CGFloat
        var width: CGFloat
        var preceding: CGFloat
        var rightToLeft: Bool
        var stringIndex: Int
        var clipLeft: CGFloat?
        var clipRight: CGFloat?
    }
    let width: CGFloat
    let height: CGFloat
    private let fontSize: CGFloat
    private let words: [LyricWord]
    private let rows: [Row]
    private let fragments: [Fragment]
    private let wordWidths: [CGFloat]

    init(line: LyricLine, fontSize: CGFloat, width: CGFloat, font: CTFont? = nil) {
        self.width = max(1, width)
        self.fontSize = fontSize
        words = line.words
        let font = font ?? CTFontCreateUIFontForLanguage(.emphasizedSystem, fontSize, nil)
            ?? CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)
        let text = NSAttributedString(string: line.text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ])
        let typesetter = CTTypesetterCreateWithAttributedString(text)
        var rows: [Row] = [], fragments: [Fragment] = [], widths = Array(repeating: CGFloat.zero, count: words.count)
        var ranges: [NSRange] = [], offset = 0
        for word in words {
            let length = word.text.utf16.count
            ranges.append(NSRange(location: offset, length: length))
            offset += length
        }
        var start = 0, top = fontSize * 0.12
        while start < text.length {
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, self.width))
            let range = CFRange(location: start, length: min(count, text.length - start))
            let shaped = CTTypesetterCreateLine(typesetter, range)
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            _ = CTLineGetTypographicBounds(shaped, &ascent, &descent, &leading)
            let row = rows.count
            let x = CGFloat(CTLineGetPenOffsetForFlush(shaped, 0, Double(self.width)))
            rows.append(Row(line: shaped, top: top, x: x, ascent: ascent, descent: descent))
            for run in CTLineGetGlyphRuns(shaped) as! [CTRun] {
                let count = CTRunGetGlyphCount(run)
                var indices = Array(repeating: CFIndex.zero, count: count)
                var positions = Array(repeating: CGPoint.zero, count: count)
                var advances = Array(repeating: CGSize.zero, count: count)
                CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
                CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
                CTRunGetAdvances(run, CFRange(location: 0, length: 0), &advances)
                let rtl = CTRunGetStatus(run).contains(.rightToLeft)
                var clusters: [CFIndex: (left: CGFloat, right: CGFloat, firstGlyph: Int, lastGlyph: Int)] = [:]
                for glyph in indices.indices {
                    let left = positions[glyph].x, right = left + advances[glyph].width
                    if let bounds = clusters[indices[glyph]] {
                        clusters[indices[glyph]] = (min(left, bounds.left), max(right, bounds.right),
                                                   min(glyph, bounds.firstGlyph), max(glyph, bounds.lastGlyph))
                    } else { clusters[indices[glyph]] = (left, right, glyph, glyph) }
                }
                let starts = clusters.keys.sorted()
                let runRange = CTRunGetStringRange(run)
                for (word, wordRange) in ranges.enumerated() {
                    var slices: [(left: CGFloat, right: CGFloat, index: Int)] = []
                    var firstGlyph = count, lastGlyph = -1
                    var clipLeft: CGFloat?, clipRight: CGFloat?
                    for (index, start) in starts.enumerated() {
                        let end = index + 1 < starts.count ? starts[index + 1] : runRange.location + runRange.length
                        let overlap = NSIntersectionRange(wordRange, NSRange(location: start, length: end - start))
                        guard overlap.length > 0, let bounds = clusters[start] else { continue }
                        let advance = bounds.right - bounds.left
                        let a = CGFloat(overlap.location - start) / CGFloat(end - start)
                        let b = CGFloat(NSMaxRange(overlap) - start) / CGFloat(end - start)
                        let left = rtl ? bounds.right - advance * b : bounds.left + advance * a
                        let right = rtl ? bounds.right - advance * a : bounds.left + advance * b
                        slices.append((left, right, overlap.location))
                        firstGlyph = min(firstGlyph, bounds.firstGlyph)
                        lastGlyph = max(lastGlyph, bounds.lastGlyph)
                        if rtl ? b < 1 : a > 0 { clipLeft = max(clipLeft ?? left, left) }
                        if rtl ? a > 0 : b < 1 { clipRight = min(clipRight ?? right, right) }
                    }
                    guard let left = slices.map(\.left).min(), let right = slices.map(\.right).max(),
                          lastGlyph >= firstGlyph else { continue }
                    fragments.append(Fragment(row: row, word: word, run: run,
                                              glyphRange: CFRange(location: firstGlyph, length: lastGlyph - firstGlyph + 1),
                                              x: left, width: max(0, right - left), preceding: 0, rightToLeft: rtl,
                                              stringIndex: slices.map(\.index).min() ?? wordRange.location,
                                              clipLeft: clipLeft, clipRight: clipRight))
                }
            }
            top += max(fontSize, ascent + descent + leading) + fontSize * 0.12
            start += range.length
        }
        fragments.sort { $0.row == $1.row ? $0.stringIndex < $1.stringIndex : $0.row < $1.row }
        for index in fragments.indices {
            let word = fragments[index].word
            fragments[index].preceding = widths[word]
            widths[word] += fragments[index].width
        }
        self.rows = rows
        self.fragments = fragments
        wordWidths = widths
        height = max(fontSize * 1.4, ceil(top))
    }

    /// With a `sweep` colour the line shows in `color` and its
    /// words turn `sweep` as they are sung; without one it shows
    /// faded and they turn `color` (Yingxia
    /// `MusicLyricDrawing.draw`, active path).
    func draw(in context: CGContext, time: Double, color: CGColor, sweep: CGColor? = nil, reduceMotion: Bool) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: 0, y: height)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        let faded = color.copy(alpha: color.alpha * 0.32) ?? color
        let dim = sweep == nil ? faded : color
        let color = sweep ?? color
        context.setTextDrawingMode(.fill)
        let gradient = CGGradient(colorsSpace: nil, colors: [color, color.copy(alpha: 0) ?? color] as CFArray,
                                  locations: [0, 1])
        for fragment in fragments {
            let word = words[fragment.word]
            let end = word.endTime ?? word.time
            let progress = end > word.time ? max(0, min(1, (time - word.time) / (end - word.time))) : 0
            let row = rows[fragment.row]
            let baseline = height - row.top - row.ascent
            let duration = end - word.time
            let ramp = min(0.22, duration * 0.3)
            let phase = ramp > 0 ? max(0, min(1, min(time - word.time, end - time) / ramp)) : 0
            let emphasis = reduceMotion ? 0 : CGFloat(phase * phase * (3 - 2 * phase))
            let lift = emphasis * fontSize * 0.045
            context.saveGState()
            if fragment.clipLeft != nil || fragment.clipRight != nil {
                let left = fragment.clipLeft.map { $0 + row.x } ?? -fontSize
                let right = fragment.clipRight.map { $0 + row.x } ?? width + fontSize
                context.clip(to: CGRect(x: left, y: -fontSize, width: max(0, right - left), height: height + fontSize * 2))
            }
            context.textPosition = CGPoint(x: row.x, y: baseline + lift)
            context.setFillColor(progress >= 1 ? color : dim)
            if emphasis > 0 {
                context.setShadow(offset: .zero, blur: fontSize * 0.1,
                                  color: color.copy(alpha: color.alpha * 0.28 * emphasis))
            }
            CTRunDraw(fragment.run, context, fragment.glyphRange)
            context.setShadow(offset: .zero, blur: 0, color: nil)
            if progress > 0, progress < 1 {
                let length = wordWidths[fragment.word]
                let feather = min(fontSize * 0.5, length * 0.5)
                let start = (length + feather) * progress - feather - fragment.preceding
                let endX = start + feather
                if let gradient, length > 0 {
                    context.setTextDrawingMode(.clip)
                    context.textPosition = CGPoint(x: row.x, y: baseline + lift)
                    CTRunDraw(fragment.run, context, fragment.glyphRange)
                    let origin = row.x + (fragment.rightToLeft ? fragment.x + fragment.width : fragment.x)
                    let direction: CGFloat = fragment.rightToLeft ? -1 : 1
                    context.drawLinearGradient(gradient,
                        start: CGPoint(x: origin + direction * start, y: baseline),
                        end: CGPoint(x: origin + direction * endX, y: baseline),
                        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                } else if length == 0 {
                    context.setFillColor(color.copy(alpha: color.alpha * progress) ?? color)
                    context.textPosition = CGPoint(x: row.x, y: baseline + lift)
                    CTRunDraw(fragment.run, context, fragment.glyphRange)
                }
            }
            context.restoreGState()
        }
    }
}
