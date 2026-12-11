import SwiftUI

// MARK: - Home glass (1.0.12, ported from Yingxia App/GlassKit.swift, GPL-3.0)
//
// Yingxia's glass modifiers, adapted to this plugin's iOS 17
// deployment target. Yingxia targets iOS 17+ with iOS 26 APIs
// everywhere; here every iOS 26 API sits behind `#available
// (iOS 26, *)`, and below iOS 26 the fallback is the same one
// Yingxia's `liveGlassSurface` uses: the shape filled with
// `.ultraThinMaterial`, plus the style's tint on top when the
// style has one. There is no `LiquidGlassSupport.current`
// kill-switch here: on iOS 26 the glass is always on.
//
// Scope was the HOME page only (toolbar icon buttons, search kind
// chips / filter menus, capsule/action buttons, the continue
// card). Since 1.0.14 the mini player bar and the big-screen
// panel use it too (`.glassSurface(.regular.interactive(), in:
// Capsule())` for the bar, `contentPanel` for the panel). The
// player skins still do not.
//
// What Yingxia does on iPhone, and what this port copies:
// - Toolbar icon buttons: 44pt glass circles
//   (`ChromeButtonStyle`: `.regular.interactive()` in a Circle).
// - Kind chips / filter menus: glass capsules
//   (`FilterChipStyle`: `.regular.interactive()` in a Capsule;
//   selected: the same glass tinted with the accent colour).
// - Capsule action buttons (`ContentControlStyle`): glass
//   capsules; prominent ones tinted with the accent colour.
// - The continue card: `contentPanel(cornerRadius: 20)` — a
//   regular glass surface in a continuous rounded rectangle.
// - Home rows are PLAIN on iPhone: Yingxia's `glassRow()` is a
//   no-op there (`buttonStyle(.plain)`); the glass row is tvOS
//   only. Rows in this plugin already use `.buttonStyle(.plain)`,
//   so they need no change.
// - Cover placeholders (`Color.secondary.opacity(0.2)` behind a
//   missing cover) are image placeholders, not button/frame
//   fills; they stay as they are.

/// A Liquid Glass recipe. On iOS 26 it is real glass; below iOS 26
/// `glassSurface` draws a material with the same tint instead.
struct GlassStyle {
    var tint: Color?
    var isInteractive = false
    var isVisible = true
    static let regular = GlassStyle()
    static let identity = GlassStyle(isVisible: false)
    func tint(_ color: Color) -> GlassStyle { var style = self; style.tint = color; return style }
    func interactive() -> GlassStyle { var style = self; style.isInteractive = true; return style }
    // `Glass` only exists in the iOS 26 SDK (Xcode 26+).
    // `@available` alone does not help: the type must exist at
    // compile time, so this is also gated on the compiler — the
    // CI runner's default Xcode 16.4 (iOS 18 SDK) has no `Glass`
    // and fails with "cannot find type 'Glass' in scope".
    // CI selects Xcode 26 (see .github/workflows/build.yml),
    // so the glass branch is live there; on an older toolchain
    // the call sites fall back to the material branch below.
    #if compiler(>=6.2)
    @available(iOS 26, *)
    var glass: Glass {
        guard isVisible else { return .identity }
        var glass = Glass.regular
        if let tint { glass = glass.tint(tint) }
        return isInteractive ? glass.interactive() : glass
    }
    #endif
}

/// `GlassEffectContainer` where it exists, so nearby glass shapes
/// blend; a plain group below iOS 26.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat?
    @ViewBuilder var content: Content
    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// A horizontal row of chips or cards (Yingxia `ScrollStrip`,
/// App/DiscoveryView.swift): a plain horizontal scroll view
/// whose ends fade into the page as it scrolls — a 20pt fade at
/// the leading edge once scrolled right, a 28pt fade at the
/// trailing edge while more content waits there. The fade is a
/// mask on the strip, so the cards dissolve into the theme
/// canvas instead of being cut hard at the screen edge.
///
/// Ported parts: the mask, the edge state, and the scroll
/// tracking (`onScrollGeometryChange` on iOS 18+, the
/// `onGeometryChange` content measurement on iOS 17, plain
/// content on iOS 16 where neither API exists — the fade then
/// stays off). Omitted: the Mac-only drag-to-scroll gesture,
/// overlay/side arrow buttons, `ScrollPosition`, the `scrollTo`
/// parameter (our strips never scroll a chip into view), and
/// the `stripDrag` environment (Mac drags only).
private struct ScrollStripMetrics: Equatable {
    var offset: CGFloat, viewport: CGFloat, maximum: CGFloat
}

struct ScrollStrip<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var edges = Edges()

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    private struct Edges: Equatable { var leading = false, trailing = false }

    var body: some View {
        measured(
            ScrollView(.horizontal, showsIndicators: false) {
                measuredContent
            }
        )
        .mask {
            HStack(spacing: 0) {
                LinearGradient(colors: [edges.leading ? .clear : .black, .black], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 20)
                Rectangle()
                LinearGradient(colors: [.black, edges.trailing ? .clear : .black], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 28)
            }
        }
    }

    private func update(_ metrics: ScrollStripMetrics) {
        let next = Self.edges(metrics)
        if next != edges { edges = next }
    }

    private static func edges(_ metrics: ScrollStripMetrics) -> Edges {
        Edges(leading: metrics.offset > 1, trailing: metrics.offset < metrics.maximum - 1)
    }

    @ViewBuilder private func measured(_ scrollView: some View) -> some View {
        if #available(iOS 18, *) {
            scrollView.onScrollGeometryChange(for: ScrollStripMetrics.self) { geometry in
                ScrollStripMetrics(offset: geometry.contentOffset.x + geometry.contentInsets.leading,
                        viewport: geometry.containerSize.width,
                        maximum: max(0, geometry.contentSize.width + geometry.contentInsets.leading
                            + geometry.contentInsets.trailing - geometry.containerSize.width))
            } action: { _, metrics in update(metrics) }
        } else {
            scrollView
        }
    }

    /// Before iOS 18 the scroll view cannot report its geometry,
    /// so the content measures the part of itself that is on
    /// screen (Yingxia's fallback; `onGeometryChange` is iOS 17+,
    /// so on iOS 16 the content is unmeasured and the fade stays
    /// off).
    @ViewBuilder private var measuredContent: some View {
        if #available(iOS 18, *) {
            content
        } else if #available(iOS 17, *) {
            content.onGeometryChange(for: ScrollStripMetrics.self) { geometry in
                let visible = geometry.bounds(of: .scrollView(axis: .horizontal)) ?? .zero
                return ScrollStripMetrics(offset: visible.minX, viewport: visible.width, maximum: max(0, geometry.size.width - visible.width))
            } action: { update($0) }
        } else {
            content
        }
    }
}

extension View {
    /// The glass behind a button, chip or card, or the frosted
    /// material fallback below iOS 26.
    @ViewBuilder func glassSurface(_ style: GlassStyle = .regular, in shape: some Shape) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            glassEffect(style.glass, in: shape)
        } else if style.isVisible {
            background {
                shape.fill(.ultraThinMaterial).overlay { if let tint = style.tint { shape.fill(tint) } }
            }
        } else {
            self
        }
        #else
        if style.isVisible {
            background {
                shape.fill(.ultraThinMaterial).overlay { if let tint = style.tint { shape.fill(tint) } }
            }
        } else {
            self
        }
        #endif
    }

    /// The frosted material `glassSurface` draws below iOS 26, on
    /// every OS: for a surface drawn in pieces, where real glass
    /// would light the edge of every piece.
    func frostedSurface(in shape: some Shape) -> some View {
        background { shape.fill(.ultraThinMaterial) }
    }

    /// A card panel: regular glass in a continuous rounded
    /// rectangle (Yingxia `contentPanel`). The continue card uses
    /// this with corner radius 20.
    func contentPanel(cornerRadius: CGFloat = 12) -> some View {
        glassSurface(.regular, in: RoundedRectangle(cornerRadius: max(cornerRadius, 14), style: .continuous))
    }

    /// List-row buttons: the Liquid Glass row on tvOS, plain on
    /// iPhone. Home rows in this plugin already use
    /// `.buttonStyle(.plain)`; this modifier only records that
    /// the plain row IS the Yingxia behaviour on iOS.
    @ViewBuilder func glassRow() -> some View {
        buttonStyle(.plain)
    }

    /// A 44pt glass circle for a toolbar icon button (Yingxia
    /// `ChromeButtonStyle`, iOS variant). The foreground stays
    /// `.primary` — unlike the player's chrome, which draws white
    /// symbols over a dark player, a home toolbar button sits on
    /// the page and must read in light and dark mode alike.
    func glassCircleButton() -> some View {
        font(.headline)
            .frame(width: 44, height: 44)
            .glassSurface(.regular.interactive(), in: Circle())
    }
}

/// Search kind / platform chips on iOS (Yingxia
/// `FilterChipStyle`): a glass capsule, tinted with the accent
/// colour while selected, with white text on the tint.
/// (1.0.52) Every selected/prominent music control must pass
/// the theme accent explicitly, or it fills a default colour
/// under a colour theme while the same control elsewhere
/// fills the theme colour. (1.0.125) The default is `.primary`,
/// not the system accent — no iOS-native colour path remains,
/// Classic included (Jack 2026-12-11); unselected chips never
/// draw the tint anyway.
struct GlassChipStyle: ButtonStyle {
    var selected: Bool
    var tint: Color = .primary
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(selected ? .white : .primary)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(minHeight: 44)
            .glassSurface(selected ? .regular.tint(tint).interactive() : .regular.interactive(), in: Capsule())
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

/// Icon + single-line text for a `GlassButtonStyle` button, with
/// Yingxia's rendered geometry spelled out: 8pt between icon and
/// text, both at `.subheadline` semibold, symbols at medium scale.
/// Yingxia writes these labels as `Label`
/// (`MusicView.swift:1091-1093`), but in this plugin a `Label`
/// inside a List row renders its icon ~1.27× too large (shuffle
/// 22×17.7pt vs Yingxia's 17×14pt) and its icon–text gap at
/// ~18–21pt instead of ~8–12pt — measured on Jack's 1.0.46
/// liked-page screenshot against Yingxia's, with no in-plugin
/// cause (no `imageScale`, no ancestor font; the search
/// magnifier and the back chevron measure identical — 16.0pt and
/// 10.3×18.3pt — in both apps, so it is not a global scale).
/// Spelling the label out reproduces Yingxia's measured rendering
/// exactly (Play 80pt, Shuffle ~114pt, Add to Up Next ~160pt, all
/// single-line); `Label` stays everywhere the label is not a
/// `GlassButtonStyle` button.
struct ControlButtonLabel: View {
    var title: String
    var systemImage: String
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.semibold))
                .imageScale(.medium)
                .accessibilityHidden(true)
            Text(title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                // (1.0.130) Never truncate: Yingxia protects the
                // whole header row with `.fixedSize()`
                // (`App/MusicPlaylistViews.swift:425`, HEAD
                // 5b02de4), so "随机播放" keeps its full width
                // even when the Duo side rail narrows the page.
                // Aloha's playlist/artist pages are Lists, where
                // row-level `.fixedSize()` broke glass-button
                // measurement (1.0.44), so the protection lives
                // in the label itself: the text always measures
                // at ideal width and the row extends into the
                // trailing inset instead of compressing it to
                // "随…" (Jack 2026-12-11). Every
                // `ControlButtonLabel` is a short pill title, so
                // no caller wants truncation.
                .fixedSize(horizontal: true, vertical: false)
        }
    }
}

/// Capsule action buttons on iOS (Yingxia `ContentControlStyle`,
/// non-large variant): a glass capsule; prominent ones are
/// tinted with the accent colour and carry white text. Disabled
/// buttons dim to 0.38, as Yingxia's style does
/// (`GlassKit.swift:2179`).
/// (1.0.52) Every prominent music control must pass the
/// theme accent explicitly (see `GlassChipStyle` above).
/// (1.0.125) The default is `.primary`, not the system accent.
struct GlassButtonStyle: ButtonStyle {
    var prominent: Bool = false
    var tint: Color = .primary
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(prominent ? .white : .primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .glassSurface(prominent ? .regular.tint(tint).interactive() : .regular.interactive(), in: Capsule())
            .contentShape(Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.72 : 1) : 0.38)
    }
}

extension Color {
    /// Yingxia `blend(with:by:)` (App/GlassKit.swift:583,
    /// verbatim): `mix(with:by:)`; before iOS 18 and tvOS 18
    /// a plain blend in sRGB.
    func blend(with other: Color, by fraction: Double) -> Color {
        if #available(iOS 18, tvOS 18, *) { return mix(with: other, by: fraction) }
        let environment = EnvironmentValues()
        let from = resolve(in: environment), to = other.resolve(in: environment)
        // Resolved components are linear; blending gamma-encoded values looks closer to mix's perceptual default.
        func encoded(_ linear: Float) -> Double { Double(pow(max(0, linear), 1 / 2.2)) }
        func mixed(_ a: Float, _ b: Float) -> Double { encoded(a) + (encoded(b) - encoded(a)) * fraction }
        return Color(.sRGB, red: mixed(from.red, to.red), green: mixed(from.green, to.green), blue: mixed(from.blue, to.blue),
                     opacity: Double(from.opacity + (to.opacity - from.opacity) * Float(fraction)))
    }
}

/// Yingxia `SectionGlyph` (App/MoreView.swift:138): a
/// section's symbol on a gradient squircle in its own
/// colour. Yingxia takes an `AppSection` (its icon and
/// `glyphTint`); this plugin has no `AppSection`, so the
/// icon and tint are passed in. Used for the home liked
/// and downloads link rows (MusicView `MusicLikedLink`
/// uses it on iOS, `SectionGlyph(section: .favorites,
/// size: MusicLayout.art)`; `MusicDownloadsLink` the
/// same with `.downloads`).
struct SectionGlyph: View {
    let icon: String
    let tint: Color
    /// Yingxia `MusicLayout.art` (MusicView.swift:339):
    /// 48pt on iPhone.
    var size: CGFloat = 48
    var body: some View {
        Image(systemName: icon)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(LinearGradient(colors: [tint.blend(with: .white, by: 0.12), tint.blend(with: .black, by: 0.2)], startPoint: .top, endPoint: .bottom),
                        in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
            .accessibilityHidden(true)
    }
}
