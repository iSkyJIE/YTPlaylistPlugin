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
                    Text(current == nil ? L.string("lyrics.color.default") : current!.hex)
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
/// one sung, in the listener's face, size, spacing and colours
/// (Yingxia `MusicLyricsPreview`,
/// `App/MusicLyricsSettings.swift:237-262`). Adaptation: the
/// preview is static — Yingxia's middle line sweeps word by
/// word on a loop, which needs the word-timing canvas; the
/// colours, face, size and spacing it previews are the same.
struct LyricsLookPreview: View {
    private var lines: [String] {
        [L.string("lyrics.preview.line1"), L.string("lyrics.preview.line2"), L.string("lyrics.preview.line3")]
    }

    var body: some View {
        let look = LyricsLook.shared
        let base: CGFloat = 22
        let size = base * look.scale
        let lit = look.sung(.white), rest = look.upcoming(.white.opacity(0.32))
        GeometryReader { proxy in
            VStack(alignment: .leading, spacing: size * 0.8 * look.lineSpacing) {
                Text(lines[0]).font(look.font(size: size, weight: .bold)).foregroundStyle(rest)
                Text(lines[1]).font(look.font(size: size, weight: .bold)).foregroundStyle(lit)
                Text(lines[2]).font(look.font(size: size, weight: .bold)).foregroundStyle(rest)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .padding(.horizontal, 20)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
        }
        .background(LinearGradient(colors: [Color(red: 0.16, green: 0.2, blue: 0.32), Color(red: 0.05, green: 0.06, blue: 0.1)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
    }
}
