import SwiftUI

// MARK: - Home glass (1.0.12, ported from Yingxia App/GlassKit.swift, GPL-3.0)
//
// Yingxia's glass modifiers, adapted to this plugin's iOS 16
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
struct GlassChipStyle: ButtonStyle {
    var selected: Bool
    var tint: Color = .accentColor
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

/// Capsule action buttons on iOS (Yingxia `ContentControlStyle`,
/// non-large variant): a glass capsule; prominent ones are
/// tinted with the accent colour and carry white text.
struct GlassButtonStyle: ButtonStyle {
    var prominent: Bool = false
    var tint: Color = .accentColor
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(prominent ? .white : .primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .glassSurface(prominent ? .regular.tint(tint).interactive() : .regular.interactive(), in: Capsule())
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}
