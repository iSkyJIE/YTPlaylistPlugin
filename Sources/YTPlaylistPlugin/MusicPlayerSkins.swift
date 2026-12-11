// MARK: - Player skins (1.0.9, Yingxia §6)
//
// Four Now Playing looks, after Yingxia `MusicPlayerSkins` /
// `MusicStudioSkin` / `Turntable/MusicTurntableSkin` (GPL-3.0 —
// structure studied and adapted; this plugin is AGPL-3.0):
//   - standard: the §3 page in NowPlayingView.swift.
//   - glass (Pro): cover fills the screen, blurred; a thick
//     glass panel floats near the bottom (width ≤ 560, height
//     420–620, corner radius 34): translucent glass on top
//     ("正在播放" + title 26pt bold + artist 16pt + album /
//     quality / failure / channel line + next-up line), near-
//     black panel below (big red time 40pt + thin scrubber +
//     transport + volume + 4 lyric lines). Close top-left,
//     AirPlay top-right. Tint follows the per-theme settings
//     glassTintLight / glassTintDark (1.0.102).
//     Ripple: Metal ripple is not available in the plugin, so a
//     tap does a small spring scale on the panel instead — see
//     the report; the gap is recorded there.
//   - studio (Pro): light console (#ECECF0 / ink #121212 / red
//     #EE3333), Yingxia's iPhone `MusicStudioPhone` 390x812
//     single column scaled to fit (scale min(1.15, w/390,
//     h/812), no floor): header (close / title / AirPlay /
//     Up Next / menu knobs, 36pt), 296pt turntable (the cover
//     as the record, tonearm swinging with the song, volume
//     knob, drag to seek), big time 58pt + "Ends in / Next
//     song in", lyrics over a dot wave (178pt, 2 lines) with
//     a red NOW line, transport (previous 56 / play 68 ink /
//     next 56 in a white capsule). Shuffle / Repeat are small
//     cards (red switch + next song / repeat mode). No volume
//     ruler on the phone — volume rides the turntable dial +
//     the hidden system slider.
//   - turntable (free): 2D approximation of Yingxia's 3D GLB
//     turntable — a spinning disc (cover as the label, turns
//     while playing, stops where it is on pause) + the queue as
//     a record-sleeve rack beside it (wide) or below it
//     (narrow): tap a sleeve to bring it forward, tap again to
//     play it. A glass panel below holds song / position /
//     transport. The panel has three states (rack / lyrics /
//     hidden), remembered across launches. Dragging turns the
//     disc, so swipe-to-dismiss is disabled — close only with
//     the chevron (see NowPlayingView
//     `.interactiveDismissDisabled`).
//
// The gap to Yingxia's 3D turntable (SceneKit + turntable.glb)
// is recorded in the parent's VERIFICATION, not here: this file
// is deliberately 2D.

import SwiftUI
import UIKit
import AVKit
import AVFoundation
import CoreImage

// MARK: - Shared bits

private func skinStyleName(_ style: PlayerStyle) -> String {
    switch style {
    case .standard: return L.string("settings.playerStyle.standard")
    case .glass: return L.string("settings.playerStyle.glass")
    case .studio: return L.string("settings.playerStyle.studio")
    case .turntable: return L.string("settings.playerStyle.turntable")
    }
}

// MARK: - Glass skin (Pro)

/// Yingxia's `MusicGlassPhone`: the cover fills the screen
/// blurred; a thick glass panel floats near the bottom.
// MARK: - Glass skin

/// Yingxia's `MusicGlassPhone` (GPL-3.0 — structure copied with
/// attribution; this plugin is AGPL-3.0): the iPhone glass slab.
/// Card: width min(560, canvas.width - 24); height min(620,
/// max(420, canvas.height - top inset - 230)); bottom just above
/// the home indicator (canvas.height - max(bottom inset, 12) - 2),
/// centred horizontally. Inside, the song pane over the dark
/// control pane: "NOW PLAYING" 11pt semibold tracking 1.6, menu
/// 34pt, title 26 bold (2 lines when the card is roomy),
/// artist 16, icon info rows, Up Next button row opening a
/// sheet; control pane: 40pt red time, scrubber, transport
/// (shuffle 38 / prev 50 / 64pt white play / next 50 / repeat
/// 38), volume, 4 lyric lines (15pt, current 18pt) fading at
/// the foot. The card is a real glass lens (`.glassSurface`,
/// iOS 26 Liquid Glass, ultraThinMaterial below); the control
/// pane is near-black with a gradient fade into the glass
/// above. No tap ripples: Yingxia's ripple machinery
/// (LiquidGlassLook / sampler) is not ported — the lens, sizes
/// and rows are. (1.0.16 rebuild: the old panel was a plain
/// black 0.85 fill with a 36pt play glyph and no shuffle /
/// repeat — none of that is Yingxia's glass.)
/// The iPhone's Glass scene as one picture: the cover blurred to fill the screen, and the cover itself across the
/// top fading into it. Drawn once per cover and screen size: the slab draws its scene again inside its lens, where
/// a live blur and mask on that copy didn't come through (the cover ended in a hard line over black).
/// Yingxia `GlassPhoneScene` (`App/MusicPlayerSkins.swift:1212-1269`), verbatim — 1.0.72 ports it because the old
/// live scene drew the clear cover as a square of side canvas.width with no clip, so in landscape the square,
/// taller than the canvas, overflowed and the cover landed off its frame. A canvas-sized picture cannot overflow:
/// the cover is drawn centred in its top square (`top.midX - drawnSize.width / 2`), exactly as here.
enum GlassPhoneScene {
    nonisolated(unsafe) private static let context = CIContext(options: [.cacheIntermediates: false])

    nonisolated static func draw(_ cover: CGImage, size: CGSize, scale: CGFloat) -> CGImage? {
        let width = Int((size.width * scale).rounded()), height = Int((size.height * scale).rounded())
        guard width > 0, height > 0,
              let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        // The copy, filling the screen, blurred and a little livelier.
        let source = CIImage(cgImage: cover)
        let fill = max(canvas.width / source.extent.width, canvas.height / source.extent.height)
        let scaled = source.transformed(by: CGAffineTransform(scaleX: fill, y: fill))
        let centred = scaled.transformed(by: CGAffineTransform(translationX: (canvas.width - scaled.extent.width) / 2 - scaled.extent.minX,
                                                               y: (canvas.height - scaled.extent.height) / 2 - scaled.extent.minY))
        let blurred = centred.clampedToExtent()
            .applyingGaussianBlur(sigma: 20 * scale)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.2])
            .cropped(to: canvas)
        if let back = context.createCGImage(blurred, from: canvas) { bitmap.draw(back, in: canvas) }
        // The cover across the top, as wide as the screen (CoreGraphics' y runs up), fading out over its lower 45%.
        let side = canvas.width
        let top = CGRect(x: 0, y: canvas.height - side, width: side, height: side)
        if let mask = fade(height: Int(side)) {
            let coverSize = CGSize(width: cover.width, height: cover.height)
            let cover_fill = max(side / coverSize.width, side / coverSize.height)
            let drawnSize = CGSize(width: coverSize.width * cover_fill, height: coverSize.height * cover_fill)
            bitmap.saveGState()
            bitmap.clip(to: top, mask: mask)
            bitmap.interpolationQuality = .high
            bitmap.draw(cover, in: CGRect(x: top.midX - drawnSize.width / 2, y: top.midY - drawnSize.height / 2,
                                          width: drawnSize.width, height: drawnSize.height))
            bitmap.restoreGState()
        }
        return bitmap.makeImage()
    }

    /// White (shown) down to 55%, easing to black (hidden) at the foot.
    private nonisolated static func fade(height: Int) -> CGImage? {
        guard height > 0,
              let gray = CGContext(data: nil, width: 1, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(),
                                        colors: [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 1), CGColor(gray: 0.5, alpha: 1), CGColor(gray: 0, alpha: 1)] as CFArray,
                                        locations: [0, 0.55, 0.78, 1])
        else { return nil }
        gray.drawLinearGradient(gradient, start: CGPoint(x: 0, y: CGFloat(height)), end: .zero, options: [])
        return gray.makeImage()
    }
}

/// The lyrics as a skin shows them (Yingxia `MusicSkinLyrics`,
/// `App/MusicPlayerSkins.swift:367-435` at 903fe33): a few
/// lines around the one being sung, which is lit (with its
/// translation under it), the others dimmed; tap a line to go
/// to it. Lyrics without times show from the top, unlit. While
/// they load, and when there are none, one quiet line says so.
/// The listener's face, size, spacing and colours apply
/// (`LyricsLook`, Yingxia `MusicLyricsLook.shared` read at
/// `:384`): spacing `size * scale * 0.6 * lineSpacing`
/// (`:395`), font scaled (`:417`), sung/upcoming colours
/// (`:418`), Show Next Line moves the window to current+next
/// (`:390-394`).
///
/// (1.0.115) Glass and studio each hand-copied this before
/// (`glassLyrics` / `waveformLyrics`) without
/// `.fixedSize(horizontal: false, vertical: true)`
/// (Yingxia `:429`) and without the appearance: in the
/// glass panel's often-shorter-than-4-lines box SwiftUI
/// compressed each line vertically and the glyphs clipped at
/// half height (Jack 2026-12-11: glass lyrics' lower half
/// cut off). With `fixedSize` the lines keep full glyph
/// height and the overflow fades at the foot, as Yingxia's
/// container intends.
///
/// Stated gaps, not invented: Yingxia's romanization line and
/// Show Translation toggle (`:372-373,420-425`) — Aloha's
/// `LyricLine` has no romanization field, so translation
/// stays always-shown as before and there is no romanization.
/// Duet alignment and background-line scaling (`:389-393,410`)
/// — no data fields, lines stay leading-aligned at full
/// scale.
struct MusicSkinLyrics: View {
    let player: PlayerViewModel
    /// Lines shown, counting the current one, and how many of
    /// them come before it (Yingxia `:376-377`).
    var lines = 4
    var before = 1
    var size: CGFloat = 15
    var currentSize: CGFloat = 18
    var lit: Color
    var dim: Color
    var empty: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // The listener's face, size, spacing and colours; each
        // is the style's own by default (Yingxia `:383-384`).
        let look = LyricsLook.shared
        if let store = player.lyricsStore,
           let lyrics = store.lyrics, !lyrics.lines.isEmpty {
            // Unsynced lyrics have no current line to follow.
            let current = lyrics.synced ? store.lineIndex(at: player.currentTime + store.timeOffset) : nil
            // With Show Next Line on, the lines shown are the
            // one being sung and the next, not the one before
            // (Yingxia `:390-394`).
            let beforeShown = look.showsNextLine ? 0 : before
            let start = min(max(0, (current ?? 0) - (current == nil ? 0 : beforeShown)),
                            max(0, lyrics.lines.count - lines))
            VStack(alignment: .leading, spacing: size * look.scale * 0.6 * look.lineSpacing) {
                ForEach(start..<min(start + lines, lyrics.lines.count), id: \.self) { index in
                    line(store: store, lyrics.lines[index], now: index == current, synced: lyrics.synced)
                        // The line leaving fades out quickly, so it never shows over the one taking its place
                        // (Yingxia `:397-399`).
                        .transition(reduceMotion ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(y: 12)),
                                                                         removal: .opacity.animation(.easeOut(duration: 0.12))))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(reduceMotion ? nil : .smooth(duration: 0.4), value: current)
        } else if let note = (player.lyricsStore?.isLoading == true) || player.isResolving
            ? L.string("lyrics.loadingShort") : empty {
            Text(note)
                .font(.system(size: size))
                .foregroundStyle(look.upcoming(dim))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func line(store: LyricsStore, _ line: LyricLine, now: Bool, synced: Bool) -> some View {
        let look = LyricsLook.shared
        let dim = look.upcoming(dim)
        return VStack(alignment: .leading, spacing: 3) {
            Text(store.displayText(line.text.isEmpty ? "♪" : line.text))
                .font(look.font(size: (now ? currentSize : size) * look.scale, weight: now ? .semibold : .regular))
                .foregroundStyle(now ? look.sung(lit) : dim)
                .lineLimit(2)
            if now, let translation = line.translation, !translation.isEmpty {
                Text(translation)
                    .font(look.font(size: size * 0.9 * look.scale, weight: .regular))
                    .foregroundStyle(dim)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(.rect)
        .onTapGesture {
            if synced { player.seek(to: line.time - store.timeOffset) }
        }
    }
}

struct GlassSkinView: View {
    let player: PlayerViewModel
    /// Yingxia's `moreMenu`, passed in from the parent (1.0.34): the same full menu every skin gets.
    /// (1.0.45) The concrete `NowPlayingMoreMenu` again — Yingxia's plain SwiftUI `Menu`. The 1.0.44
    /// UIKit replacement is gone: the player is `@Observable` now, so the parent body that builds
    /// this menu does not re-run on playback ticks and the menu value is never re-created (see
    /// `NowPlayingMoreMenu` for the mechanism).
    let menu: NowPlayingMoreMenu
    @State private var showsQueue = false
    /// The cover as a bitmap, and the scene drawn from it for this screen (Yingxia `MusicGlassPhone.cover` /
    /// `drawn`, `App/MusicPlayerSkins.swift:878-884`). The scene is drawn once per cover and canvas size, off
    /// the main actor, and fades in when ready.
    @State private var sceneCover: CGImage?
    @State private var drawnScene: CGImage?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The ink for the clear glass, read from the scene under the slab (Yingxia `LiquidGlassLook`); the last ink
    /// opened in, so the next song starts in it rather than flipping once the scene is read.
    @State private var glassLook = LiquidGlassLook.unread(dark: false, lastInk: nil)
    @AppStorage(LiquidGlass.lastInkKey) private var lastInk = ""
    /// A tap's water ripples on the slab, and where the lyrics start in the dark panel (the dots fade out above them).
    @State private var ripples: [(point: CGPoint, start: Date)] = []
    @State private var lyricsTop = CGFloat.infinity
    /// The system volume, read and set through a hidden volume
    /// view (Yingxia `MusicGlassPhone`, `App/MusicPlayerSkins.swift:900-901`
    /// at 903fe33).
    @State private var system = MusicVolumeSlider.SystemSlider()
    @State private var level = Double(AVAudioSession.sharedInstance().outputVolume)

    /// What the scene draw is keyed on (Yingxia `SceneKey`, `App/MusicPlayerSkins.swift:998`): a new cover or a
    /// new canvas size (rotate / fold) redraws the scene.
    private struct GlassSceneKey: Hashable {
        let cover: ObjectIdentifier?
        let canvas: CGSize
    }

    /// What the ink read is keyed on (Yingxia `ReadKey`, `App/MusicPlayerSkins.swift:1003-1008`, minus the scheme
    /// and the tint: Aloha's skin forces dark presentation, so the read always uses the light-mode rule).
    private struct GlassReadKey: Hashable {
        let cover: ObjectIdentifier?
        let canvas: CGSize
    }

    /// The cover as a bitmap for the scene draw: downscaled to 1200 on its long side, the poster side
    /// (`MusicArtwork.side`, `App/MusicMiniPlayer.swift:36-38`), so the draw stays cheap. Same shape as
    /// `TurntableStageDirector.coverImage` (private to that file, so a local copy here).
    private static func coverImage(url: URL) async -> CGImage? {
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let image = UIImage(data: data), let cg = image.cgImage else { return nil }
        return downscaled(cg, to: 1200)
    }

    private static func downscaled(_ image: CGImage, to pixels: Int) -> CGImage? {
        let scale = CGFloat(pixels) / CGFloat(max(image.width, image.height))
        guard scale < 1 else { return image }
        let width = max(1, Int(CGFloat(image.width) * scale)), height = max(1, Int(CGFloat(image.height) * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    /// Yingxia's `MusicGlassPhone.card(in:insets:)` (GPL-3.0),
    /// verbatim: width min(560, canvas - 24); bottom =
    /// canvas.height - max(bottom inset, 12) - 2; height =
    /// min(620, max(420, canvas.height - top inset - 230)).
    /// NO available-space cap: 1.0.25 added one because the
    /// canvas it used was the safe-area size (outer landscape
    /// 678x432: only 396 available, so the 420 floor cut the
    /// song pane off). Yingxia's canvas is the FULL window —
    /// the inner GeometryReader ignores the safe area — so
    /// the 420 floor always fits (outer landscape 678x466:
    /// height 420, y 10..430).
    private static func card(in canvas: CGSize, insets: EdgeInsets) -> CGRect {
        let width = min(560, canvas.width - 24)
        let bottom = canvas.height - max(insets.bottom, 12) - 2
        let height = min(620, max(420, canvas.height - insets.top - 230))
        return CGRect(x: ((canvas.width - width) / 2).rounded(), y: (bottom - height).rounded(), width: width, height: height)
    }

    var body: some View {
        // Yingxia's `MusicGlassPhone.body`, verbatim in
        // structure: an OUTER GeometryReader reads the safe
        // area, an INNER one reads the canvas and ignores the
        // safe area — the canvas is the full window, and the
        // card is laid out on it. 1.0.25 used a single reader
        // on the safe-area size plus a root-passed container
        // and a height cap; the card's horizontal extent came
        // out wrong in portrait (visible 0–204pt instead of
        // 54–614) while its height/y matched exactly. The
        // lens stays Aloha's `glassSurface` (Yingxia's Metal
        // `liquidGlass` is not ported); the ink sampler and
        // the look ARE ported (`LiquidGlass.swift`), and a tap
        // on the slab ripples it like water (the rings are
        // drawn; the bend itself lives in the shader).
        GeometryReader { outer in
            let insets = outer.safeAreaInsets
            GeometryReader { proxy in
                let canvas = proxy.size
                let card = Self.card(in: canvas, insets: insets)
                ZStack(alignment: .topLeading) {
                    scene(canvas: canvas)
                        .frame(width: canvas.width, height: canvas.height)
                    // Paused once nothing ripples.
                    TimelineView(.animation(paused: ripples.isEmpty)) { timeline in
                        let waves = liveRipples(at: timeline.date)
                        VStack(spacing: 0) {
                            songPane(roomy: card.height > 560)
                                .frame(height: card.height * 0.38)
                            controlPane
                        }
                        .frame(width: card.width, height: card.height)
                        .glassSurface(lensTint, in: RoundedRectangle(cornerRadius: 34, style: .circular))
                        .overlay {
                            RippleRings(waves: waves)
                                .clipShape(RoundedRectangle(cornerRadius: 34, style: .circular))
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(width: card.width, height: card.height)
                    // Alongside the buttons' own taps, so they still work (Yingxia `MusicGlassPhone.body`).
                    .simultaneousGesture(SpatialTapGesture().onEnded { ripple(at: $0.location) })
                    .offset(x: card.minX, y: card.minY)
                    topBar
                        .padding(.horizontal, 16)
                        .padding(.top, insets.top + 6)
                }
                .frame(width: canvas.width, height: canvas.height)
                // (1.0.81) The scene draws from the cached song's
                // own cover file when it has one — Yingxia
                // `PosterLoader` (`App/GlassKit.swift:1471`).
                // `coverImage` reads with URLSession, which also
                // reads a file URL.
                .task(id: player.currentCoverURL) {
                    // A new song clears the old scene first, so the previous song's cover never lingers.
                    guard let url = player.currentCoverURL else { sceneCover = nil; return }
                    sceneCover = nil
                    guard let image = await Self.coverImage(url: url), !Task.isCancelled else { return }
                    sceneCover = image
                }
                .task(id: GlassSceneKey(cover: sceneCover.map(ObjectIdentifier.init), canvas: canvas)) {
                    guard let cover = sceneCover else { drawnScene = nil; return }
                    let scale = displayScale
                    let image = await Task.detached(priority: .userInitiated) { GlassPhoneScene.draw(cover, size: canvas, scale: scale) }.value
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeInOut(duration: 0.5)) { drawnScene = image }
                }
                .task(id: GlassReadKey(cover: drawnScene.map(ObjectIdentifier.init), canvas: canvas)) {
                    readGlass(canvas: canvas, card: card)
                }
                .task(id: ripples.last?.start) {
                    // Stop the clock once the last ripple has faded (Yingxia `MusicGlassPhone.body`).
                    try? await Task.sleep(for: .seconds(LiquidGlass.rippleLife + 0.1))
                    let now = Date()
                    ripples.removeAll { now.timeIntervalSince($0.start) >= LiquidGlass.rippleLife }
                }
            }
            .ignoresSafeArea()
        }
        // The system's volume, read and set through a hidden
        // volume view, as the standard player's slider does
        // (Yingxia `App/MusicPlayerSkins.swift:950-952`).
        .background { MusicVolumeSlider.HiddenVolumeView(system: system).frame(width: 1, height: 1).opacity(0.01) }
        .onReceive(AVAudioSession.sharedInstance().publisher(for: \.outputVolume)) { level = Double($0) }
        .preferredColorScheme(.dark)
        .foregroundStyle(.white)
        .sheet(isPresented: $showsQueue) {
            UpNextPanelView(player: player)
                .padding(.horizontal, 28)
                .padding(.top, 28)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .preferredColorScheme(.dark)
        }
    }

    /// The scene behind the slab (Yingxia's `GlassPhoneScene`, drawn once per cover and screen size): one
    /// canvas-sized picture, or a dark gradient before the cover arrives (`App/MusicPlayerSkins.swift:1004-1016`).
    /// 1.0.72: the old live scene drew the clear cover as a square of side canvas.width with no clip, so in
    /// landscape the square, taller than the canvas, overflowed and the cover landed off its frame; the picture
    /// is exactly canvas-sized, so it cannot overflow, and the cover inside it is centred
    /// (`top.midX - drawnSize.width / 2`).
    @ViewBuilder private func scene(canvas: CGSize) -> some View {
        if let drawn = drawnScene {
            Image(decorative: drawn, scale: 1)
                .resizable()
                .frame(width: canvas.width, height: canvas.height)
        } else {
            LinearGradient(colors: [Color(white: 0.28), Color(white: 0.08)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    /// The ink for the clear glass, read from the scene under the slab (Yingxia `MusicGlassPhone.read`,
    /// `App/MusicPlayerSkins.swift:1031-1038`). Aloha's skin forces dark presentation, so the scheme-based
    /// branch would never adapt; the song pane is clear glass over the cover, so its ink follows the cover
    /// by Yingxia's light-mode rule (`dark: false`). The surface is the whole card, as in Yingxia.
    private func readGlass(canvas: CGSize, card: CGRect) {
        let current = LiquidGlassInk(rawValue: lastInk)
        let reading = drawnScene.flatMap { LiquidGlassSampler.read($0, canvas: canvas, surface: card) }
        let next = LiquidGlassLook.read(reading, dark: false, current: current, tint: 1.0)
        withAnimation(.smooth(duration: 0.45)) { glassLook = next }
        lastInk = next.tokens.ink.rawValue
    }

    private func ripple(at point: CGPoint) {
        // The skin only exists while the player is presented (Yingxia also guards `presentsPlayer`, which
        // Aloha has no flag for).
        guard !reduceMotion else { return }
        let now = Date()
        ripples = Array(ripples.filter { now.timeIntervalSince($0.start) < LiquidGlass.rippleLife }.suffix(3)) + [(point: point, start: now)]
    }

    private func liveRipples(at date: Date) -> [(point: CGPoint, age: Double)] {
        ripples.map { ($0.point, date.timeIntervalSince($0.start)) }.filter { $0.age >= 0 && $0.age < LiquidGlass.rippleLife }
    }

    /// Close on the left, AirPlay on the right, over the cover
    /// (Yingxia `MusicGlassPhone.topBar`).
    private var topBar: some View {
        HStack {
            Button { player.closeNowPlaying() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .glassSurface(.regular, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L.string("player.close"))
            Spacer()
            GlassRoutePicker()
                .frame(width: 40, height: 40)
                .glassSurface(.regular, in: Circle())
                .accessibilityLabel(L.string("nowplaying.airPlay"))
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }

    /// The lens tint from settings, as a faint wash on the glass
    /// (Yingxia `LiquidGlass` tint). (1.0.102) The value now comes
    /// per appearance — `scheme == .dark ? darkTint : lightTint`
    /// (Yingxia `App/MusicPlayerSkins.swift:509`) — from the two
    /// sliders, 0...1.5. The wash keeps Aloha's light↔dark axis
    /// (0 = white 0.15, 0.75 = clear, 1.5 = black 0.25), rescaled
    /// from the new range, so an old 0.5 (migrated to 0.75 on both
    /// sides) still reads clear. Note: Now Playing forces dark,
    /// so in the player the scheme reads dark and the dark slider
    /// is the live one; the light slider is read by the same
    /// mechanism and applies wherever the scheme is light.
    @Environment(\.colorScheme) private var scheme
    private var lensTint: GlassStyle {
        let tint = player.glassTint(for: scheme) / 1.5
        if tint < 0.5 {
            return .regular.tint(Color.white.opacity((0.5 - tint) * 0.3))
        }
        return .regular.tint(Color.black.opacity((tint - 0.5) * 0.5))
    }

    /// The song pane (Yingxia `MusicGlassPhone.songPane`): the
    /// clear glass over the scene.
    private func songPane(roomy: Bool) -> some View {
        let ink = glassLook.tokens.ink
        let next = player.upNextTracks.first
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(L.string("nowplaying.playingNow"))
                    .textCase(.uppercase)
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(1.6)
                    .glassInk(ink, secondary: true)
                Spacer()
                // The passed-in menu (Yingxia's `moreMenu`):
                // built once by the parent, never re-created on
                // playback ticks (see `NowPlayingMoreMenu`).
                // (1.0.112) The tap area is the label's own
                // 34pt frame (see `NowPlayingMoreMenu.label`);
                // a content shape out here never widened it.
                menu
                    .glassInk(ink)
                    .offset(y: -8)
            }
            Text(player.currentTrack?.title ?? "")
                .font(.system(size: 26, weight: .bold))
                .lineLimit(roomy ? 2 : 1)
                .minimumScaleFactor(0.7)
                .glassInk(ink)
            Text(player.currentTrack?.displayArtist ?? L.string("player.unknownArtist"))
                .font(.system(size: 16))
                .glassInk(ink, secondary: true)
                .lineLimit(1)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 7) {
                if let errorKey = player.errorKey {
                    infoRow("exclamationmark.triangle", L.string(errorKey), ink: ink)
                } else if player.isResolving {
                    infoRow("antenna.radiowaves.left.and.right", L.string("nowplaying.resolving"), ink: ink)
                } else if let album = player.currentTrack?.album, !album.isEmpty, album != player.currentTrack?.title {
                    infoRow("opticaldisc", album, ink: ink)
                }
                if let quality = player.audioSourceLabel {
                    infoRow("waveform", quality, ink: ink)
                }
                if roomy, let credit = player.currentChannelCredit {
                    infoRow("info.circle", credit, ink: ink)
                }
            }
            .padding(.top, 12)
            Spacer(minLength: 8)
            Button { showsQueue = true } label: {
                HStack(spacing: 10) {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 18)
                        .glassInk(ink, secondary: true)
                    Text(L.string("nowplaying.upNext"))
                        .font(.system(size: 14, weight: .semibold))
                        .glassInk(ink)
                    Text(next?.track.title ?? L.string("nowplaying.upNext.empty"))
                        .font(.system(size: 14))
                        .glassInk(ink, secondary: true)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .glassInk(ink, secondary: true)
                }
                .frame(height: 30)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 24)
        .padding(.top, 22)
        .padding(.bottom, 12)
    }

    private func infoRow(_ symbol: String, _ text: String, ink: LiquidGlassInk) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 18)
                .glassInk(ink, secondary: true)
            Text(text)
                .font(.system(size: 14))
                .lineLimit(1)
                .glassInk(ink)
        }
    }

    /// The dark panel (Yingxia `MusicGlassPhone.controlPane`).
    private var controlPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                Text(formatTime(player.currentTime))
                    .font(.system(size: 40, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(Color(red: 0.96, green: 0.26, blue: 0.19))
                    .contentTransition(.numericText())
                Spacer(minLength: 12)
                LikeCurrentButton(player: player, size: 17, frame: 38,
                                  on: Color(red: 0.96, green: 0.26, blue: 0.19), off: .white.opacity(0.8)) {
                    Circle().fill(.white.opacity(0.1))
                }
            }
            SeekBar(player: player)
                .padding(.top, 4)
            transport
                .padding(.top, 8)
            // The system volume, as the side buttons set it
            // (Yingxia `MusicGlassPhone.volume`,
            // `App/MusicPlayerSkins.swift:1215-1222` at 903fe33).
            // (1.0.115) This was Aloha's custom `VolumeBar`
            // (40pt tall) until now; Yingxia's system `Slider`
            // is ~31pt, and the ~9pt goes back to the lyrics
            // box below. The shared `VolumeBar` itself is
            // unchanged — the standard skin still uses it.
            HStack(spacing: 12) {
                Image(systemName: "speaker.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.6))
                Slider(value: Binding(get: { level }, set: { level = $0; system.set($0) }), in: 0...1)
                    .accessibilityLabel(L.string("player.volume"))
                Image(systemName: "speaker.wave.3.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.6))
            }
            .padding(.top, 14)
            // The rest of the panel: the lyrics, fading out at
            // the foot rather than cut (Yingxia
            // `App/MusicPlayerSkins.swift:1130-1140`).
            MusicSkinLyrics(player: player, lines: 4, before: 1, size: 15, currentSize: 18,
                            lit: .white, dim: .white.opacity(0.68), empty: L.string("lyrics.none"))
                .shadow(color: .black.opacity(0.7), radius: 4)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.paneSpace)).minY } action: { lyricsTop = $0 }
                .padding(.top, 16)
                .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
                .clipped()
                .mask(LinearGradient(stops: [.init(color: .black, location: 0.7), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
        }
        .padding(.horizontal, 24)
        .padding(.top, 22)
        .padding(.bottom, 10)
        .foregroundStyle(.white)
        .tint(.white)
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .coordinateSpace(.named(Self.paneSpace))
        .background {
            // Near-black, easing in from the clear glass above, with the loading animation's dots across it in
            // the cover's colours, down to just above the lyrics (Yingxia `MusicGlassPhone.controlPane`).
            let shape = UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 34, bottomTrailingRadius: 34, topTrailingRadius: 0, style: .circular)
            ZStack {
                // A long ease, so over a light cover the clear glass never ends in a line.
                shape
                    .fill(Color.black.opacity(0.93))
                    .mask {
                        LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.5), location: 0.16), .init(color: .black, location: 0.32)], startPoint: .top, endPoint: .bottom)
                    }
                GlassDotField(playing: player.isPlaying, cover: sceneCover)
                    .opacity(0.45)
                    .mask {
                        GeometryReader { field in
                            // The field starts 60 points above the panel.
                            let height = max(1, field.size.height)
                            let gone = min(1, max(0.37, (lyricsTop + 60 - 6) / height))
                            let full = max(0.35, gone - 44 / height)
                            LinearGradient(stops: [.init(color: .clear, location: 0.12), .init(color: .black, location: 0.35),
                                                   .init(color: .black, location: full), .init(color: .clear, location: gone)],
                                           startPoint: .top, endPoint: .bottom)
                        }
                    }
                    .clipShape(shape)
            }
            .padding(.top, -60)
            // Drawing only: it reaches 60 points up into the clear glass, over Up Next, and took its taps (#4969, #5055).
            .allowsHitTesting(false)
        }
    }

    private static var paneSpace: String { "glassPhonePane" }

    /// Shuffle / prev / 64pt play / next / repeat (Yingxia
    /// `MusicGlassPhone.transport`).
    private var transport: some View {
        HStack(spacing: 0) {
            roundButton("shuffle", size: 15, frame: 38, on: player.queue?.isShuffling == true, label: L.string("nowplaying.shuffle")) { player.toggleShuffle() }
                .disabled((player.queue?.tracks.count ?? 0) < 2)
            Spacer(minLength: 0)
            roundButton("backward.fill", size: 24, frame: 50, label: L.string("player.previous")) { player.previousTrack() }
            Spacer(minLength: 0)
            playButton
            Spacer(minLength: 0)
            roundButton("forward.fill", size: 24, frame: 50, label: L.string("player.next")) { player.nextTrack() }
                .disabled(player.queue?.hasNext != true)
            Spacer(minLength: 0)
            roundButton(repeatIcon, size: 15, frame: 38, on: (player.queue?.repeatMode ?? .off) != .off, label: repeatLabel) { player.cycleRepeatMode() }
        }
    }

    private func roundButton(_ symbol: String, size: CGFloat, frame: CGFloat, on: Bool = false, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(width: frame, height: frame)
                .background(Color.white.opacity(on ? 0.16 : 0), in: Circle())
                .contentShape(Circle())
                .playPauseSymbolTransition()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// The 64pt white play button (Yingxia `MusicSkinPlayButton`
    /// diameter 64, white fill, black ink: glyph diameter x 0.36
    /// bold, nudged right by diameter x 0.03 while it shows play).
    private var playButton: some View {
        Button {
            if player.errorKey != nil {
                player.retryCurrentTrack()
            } else {
                player.togglePlayPause()
            }
        } label: {
            Group {
                if player.isResolving && !player.isPlaying && player.errorKey == nil {
                    // While a channel is found and nothing plays yet: the app's breathing dots take the ink;
                    // Classic keeps a spinner (Yingxia `MusicSkinPlayButton`, `App/MusicPlayerSkins.swift:436-485`).
                    if LoadingStyle.isClassic {
                        ProgressView()
                            .tint(.black)
                    } else {
                        BreathingDots(size: 64 * 0.36, color: .black)
                    }
                } else {
                    Image(systemName: player.errorKey != nil ? "arrow.clockwise" : (player.isPlaying ? "pause.fill" : "play.fill"))
                        .font(.system(size: 64 * 0.36, weight: .bold))
                        .foregroundStyle(.black)
                        .offset(x: !player.isPlaying && player.errorKey == nil ? 64 * 0.03 : 0)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: 64, height: 64)
            .background(.white, in: Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L.string(player.isPlaying ? "player.pause" : "player.play"))
    }

    private var repeatIcon: String {
        switch player.queue?.repeatMode ?? .off {
        case .off: return "repeat"
        case .all: return "repeat"
        case .one: return "repeat.1"
        }
    }

    private var repeatLabel: String {
        switch player.queue?.repeatMode ?? .off {
        case .off: return L.string("nowplaying.repeat.off")
        case .all: return L.string("nowplaying.repeat.all")
        case .one: return L.string("nowplaying.repeat.one")
        }
    }

}

/// Like for the song playing, in Now Playing (Yingxia `MusicLikeCurrentButton`, `App/MusicLikeCurrentButton.swift:7-41`):
/// one tap, without opening the menu. Each player style places it where its own buttons are and draws it in
/// their ink, on their plate. Rose once liked, or the style's own red. Aloha's rose is the liked-heart colour
/// (0.95, 0.38, 0.42); each placement passes its own `on`.
struct LikeCurrentButton<Plate: View>: View {
    let player: PlayerViewModel
    var size: CGFloat = 15
    var frame: CGFloat = 30
    var on: Color = Color(red: 0.95, green: 0.38, blue: 0.42)
    var off: Color = .secondary
    @ViewBuilder var plate: () -> Plate

    var body: some View {
        if player.currentTrack != nil {
            let liked = player.isCurrentTrackLiked
            Button { player.toggleLikeCurrentTrack() } label: {
                Image(systemName: liked ? "heart.fill" : "heart")
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(liked ? on : off)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: frame, height: frame)
                    .background { plate() }
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L.string(liked ? "favorites.unlike" : "favorites.like"))
        }
    }
}

extension LikeCurrentButton where Plate == EmptyView {
    init(player: PlayerViewModel, size: CGFloat = 15, frame: CGFloat = 30,
         on: Color = Color(red: 0.95, green: 0.38, blue: 0.42), off: Color = .secondary) {
        self.init(player: player, size: size, frame: frame, on: on, off: off) { EmptyView() }
    }
}

/// The system's AirPlay button, white over the cover
/// (Yingxia's `GlassRoutePicker`, `MusicPlayerSkins.swift:1262-1272`:
/// white tint, red active).
private struct GlassRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = UIColor(red: 0.96, green: 0.26, blue: 0.19, alpha: 1)
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}

/// The system's AirPlay button, white (Yingxia's
/// `TurntableRoutePicker`, `MusicTurntableSkin.swift:618-627`:
/// white tint, white active).
private struct TurntableRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = .white
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}

// MARK: - Studio skin (Pro)

/// Yingxia's `MusicStudioPhone` (GPL-3.0 — structure copied
/// with attribution; this plugin is AGPL-3.0): the iPhone
/// studio, design 390x812 — NOT the Mac two-column
/// `MusicStudioNowPlaying` (1020x608) this skin copied in
/// 1.0.11, which renders 612pt wide on the Duo outer screen
/// and overflows both sides (Jack 2026-12-07 21:06: all four
/// skins still enlarged). Single column: header (close,
/// title, AirPlay, Up Next, menu), the 296pt turntable, the
/// 58pt time, the lyrics waveform (178pt, 2 lyric lines),
/// transport (prev 56 / play 68 / next 56 in a capsule),
/// Shuffle / Repeat cards. Scale = min(1.15, width/390,
/// height/812), no floor, no y offset. The volume ruler is
/// gone: the phone studio has no visible volume control
/// (volume rides the turntable dial + the hidden system
/// slider, as in Yingxia). The turntable's Figma layers are
/// not in this repo, so the body, record, grooves and arm
/// are drawn with shapes at Yingxia's exact design
/// coordinates; the dot wave stands in for HeroDotGrid (no
/// audio-level tap in the plugin).
struct StudioSkinView: View {
    let player: PlayerViewModel
    /// Yingxia's `moreMenu`, passed in from the parent (1.0.34): the same full menu every skin gets.
    /// (1.0.45) The concrete `NowPlayingMoreMenu` again — Yingxia's plain SwiftUI `Menu`. The 1.0.44
    /// UIKit replacement is gone: the player is `@Observable` now, so the parent body that builds
    /// this menu does not re-run on playback ticks and the menu value is never re-created (see
    /// `NowPlayingMoreMenu` for the mechanism).
    let menu: NowPlayingMoreMenu
    @State private var showingQueue = false
    /// The system volume, after Yingxia's `MusicStudioPhone`
    /// verbatim: a `@State` level plus the shared hidden
    /// volume view's `SystemSlider` (1.0.27; the old
    /// `VolumeBridge` ObservableObject is gone — the studio
    /// skin mounts this on every switch to the style, and the
    /// switch crashed on 1.0.26, so the mechanism is now
    /// Yingxia's proven one, not a local reconstruction; see
    /// BUILD_LOG 1.0.27 for what is and is not proven about
    /// that crash).
    @State private var system = MusicVolumeSlider.SystemSlider()
    @State private var level = Double(AVAudioSession.sharedInstance().outputVolume)

    /// Yingxia's exact design numbers (`MusicStudioPhone`).
    private static let designWidth: CGFloat = 390
    private static let designHeight: CGFloat = 812
    private static let deck: CGFloat = 296

    private let ink = Color(white: 0.07)
    private let studioGrey = Color(white: 0.55)
    private let studioRed = Color(red: 0.93, green: 0.2, blue: 0.2)

    /// The system volume, through the hidden MPVolumeView
    /// (Yingxia's `MusicStudioPhone.volume`).
    private var volumeBinding: Binding<Double> {
        Binding(get: { level }, set: { level = $0; system.set($0) })
    }

    var body: some View {
        // Yingxia's `MusicStudioPhone.body`, verbatim: one
        // GeometryReader, scale = min(1.15, width/390,
        // height/812), the 390x812 design framed and scaled,
        // then framed to the reader's size. No root-passed
        // container, no ZStack, no ignoresSafeArea on the
        // skin — 1.0.25 centred the design from the root's
        // container inside a ZStack with ignoresSafeArea, and
        // portrait sat off the right edge, almost invisible.
        // The backdrop and the hidden volume view are
        // `.background`s, as in Yingxia.
        GeometryReader { proxy in
            let scale = min(1.15, proxy.size.width / Self.designWidth, proxy.size.height / Self.designHeight)
            VStack(spacing: 0) {
                header
                StudioTurntableView(player: player, volume: volumeBinding, side: Self.deck)
                    .padding(.top, 14)
                timeRow
                    .padding(.top, 12)
                StudioWaveformView(player: player)
                    .frame(height: 178)
                    .padding(.top, 8)
                transport
                    .padding(.top, 14)
                modes
                    .padding(.top, 14)
            }
            .padding(.horizontal, 16)
            .frame(width: Self.designWidth, height: Self.designHeight, alignment: .top)
            .scaleEffect(scale)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .foregroundStyle(ink)
        .tint(studioRed)
        .background { StudioBackdropView() }
        .background { MusicVolumeSlider.HiddenVolumeView(system: system).frame(width: 1, height: 1).opacity(0.01) }
        .onReceive(AVAudioSession.sharedInstance().publisher(for: \.outputVolume)) { level = Double($0) }
        .environment(\.colorScheme, .light)
        // The root forces dark (see NowPlayingView); the light
        // skin needs its own preferred scheme, as before.
        .preferredColorScheme(.light)
    }

    // MARK: Header

    /// Close, the song, AirPlay, Up Next and the song's menu
    /// (Yingxia's `MusicStudioPhone.header`).
    private var header: some View {
        HStack(spacing: 10) {
            knobButton(systemName: "chevron.down") {
                player.closeNowPlaying()
            }
            .accessibilityLabel(L.string("player.close"))
            VStack(alignment: .leading, spacing: 2) {
                Text(player.currentTrack?.title ?? "")
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(1)
                Text(studioSubtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(studioGrey)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            LikeCurrentButton(player: player, size: 14, frame: 36, on: studioRed, off: ink) {
                StudioKnobView(diameter: 36)
            }
            StudioRoutePickerView()
                .frame(width: 36, height: 36)
                .background { StudioKnobView(diameter: 36) }
            knobButton(systemName: "list.bullet") {
                showingQueue.toggle()
            }
            .accessibilityLabel(L.string("nowplaying.upNext"))
            .popover(isPresented: $showingQueue, arrowEdge: .top) {
                StudioQueueView(player: player)
            }
            // The passed-in menu in its 36pt knob, like the other knobs on this row (Yingxia's
            // `moreMenu`, built once by the parent).
            // (1.0.112) The tap area is the label's own 36pt
            // frame (see `NowPlayingMoreMenu.label`).
            menu
                .background { StudioKnobView(diameter: 36) }
        }
        .frame(height: 40)
    }

    private var studioSubtitle: String {
        var parts: [String] = []
        if let artist = player.currentTrack?.displayArtist { parts.append(artist) }
        if let album = player.currentTrack?.album { parts.append(album) }
        return parts.joined(separator: " — ")
    }

    private func knobButton(systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(ink)
                .frame(width: 36, height: 36)
                .background { StudioKnobView(diameter: 36) }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Time

    /// The time large, and what comes next beside it
    /// (Yingxia's `MusicStudioPhone.time`).
    private var timeRow: some View {
        HStack(alignment: .lastTextBaseline, spacing: 12) {
            StudioTimeView(seconds: player.currentTime, size: 58)
            Spacer(minLength: 0)
            endsInLine
        }
    }

    private var endsInLine: some View {
        Group {
            if let errorKey = player.errorKey {
                Text(L.string(errorKey)).foregroundStyle(studioRed)
            } else if player.isResolving {
                Text(L.string("nowplaying.resolving"))
            } else if player.duration > 0 {
                Text(String(format: L.string(player.upNextTracks.isEmpty ? "studio.endsIn" : "studio.nextSong"),
                            formatTime(max(0, player.duration - player.currentTime))))
            }
        }
        .font(.system(size: 13, weight: .medium))
        .monospacedDigit()
        .foregroundStyle(studioGrey)
        .multilineTextAlignment(.trailing)
        .lineLimit(2)
    }

    // MARK: Transport

    /// Previous / play (68pt ink) / next in a white capsule
    /// (Yingxia's `MusicStudioPhone.transport`).
    private var transport: some View {
        HStack(spacing: 14) {
            StudioRoundButtonView(symbol: "backward.fill", label: L.string("player.previous"), diameter: 56) {
                player.previousTrack()
            }
            Button {
                if player.errorKey != nil {
                    player.retryCurrentTrack()
                } else {
                    player.togglePlayPause()
                }
            } label: {
                Group {
                    if player.isResolving && !player.isPlaying && player.errorKey == nil {
                        // While a channel is found and nothing plays yet: the app's breathing dots take the ink;
                        // Classic keeps a spinner (Yingxia `MusicSkinPlayButton`, `App/MusicPlayerSkins.swift:436-485`).
                        if LoadingStyle.isClassic {
                            ProgressView()
                                .tint(.white)
                        } else {
                            BreathingDots(size: 68 * 0.36, color: .white)
                        }
                    } else {
                        // Yingxia `MusicSkinPlayButton` (diameter 68
                        // here): glyph diameter x 0.36 bold, nudged
                        // right by diameter x 0.03 while it shows play.
                        Image(systemName: player.errorKey != nil ? "arrow.clockwise" : (player.isPlaying ? "pause.fill" : "play.fill"))
                            .font(.system(size: 68 * 0.36, weight: .bold))
                            .foregroundStyle(.white)
                            .offset(x: !player.isPlaying && player.errorKey == nil ? 68 * 0.03 : 0)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: 68, height: 68)
                .background(ink, in: Circle())
            }
            .buttonStyle(.plain)
            .shadow(color: .black.opacity(0.25), radius: 8, y: 5)
            StudioRoundButtonView(symbol: "forward.fill", label: L.string("player.next"), diameter: 56) {
                player.nextTrack()
            }
            .disabled(player.queue?.hasNext != true)
        }
        .padding(8)
        .background {
            Capsule().fill(Color(white: 0.97))
                .shadow(color: .black.opacity(0.08), radius: 14, y: 8)
                .shadow(color: .white, radius: 6, x: -3, y: -3)
        }
    }

    // MARK: Mode cards

    /// Shuffle, with the next song, and Repeat, as two small
    /// cards with red switches (Yingxia's
    /// `MusicStudioPhone.modes`).
    private var modes: some View {
        HStack(spacing: 10) {
            modeCard(symbol: "shuffle", title: L.string("nowplaying.shuffle"), on: player.queue?.isShuffling == true,
                     detail: player.upNextTracks.first?.track.title ?? L.string("nowplaying.upNext.empty"),
                     enabled: (player.queue?.tracks.count ?? 0) > 1) { player.toggleShuffle() }
            modeCard(symbol: repeatSymbol, title: L.string("nowplaying.menu.repeat"), on: player.queue?.repeatMode != .off,
                     detail: repeatModeText,
                     enabled: true) { player.cycleRepeatMode() }
        }
    }

    private var repeatSymbol: String {
        player.queue?.repeatMode == .one ? "repeat.1" : "repeat"
    }

    private var repeatModeText: String {
        switch player.queue?.repeatMode ?? .off {
        case .off: return L.string("nowplaying.repeat.off")
        case .all: return L.string("nowplaying.repeat.all")
        case .one: return L.string("nowplaying.repeat.one")
        }
    }

    /// A small card: a pill naming the mode and its red
    /// switch, then what it means now (Yingxia's
    /// `MusicStudioPhone.mode`).
    private func modeCard(symbol: String, title: String, on: Bool, detail: String, enabled: Bool, toggle: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Label(title, systemImage: symbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(white: 0.4))
                    .lineLimit(1)
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background {
                        Capsule().fill(Color(white: 0.95))
                            .overlay { Capsule().strokeBorder(Color(white: 0.82), lineWidth: 0.5) }
                    }
                Spacer(minLength: 0)
                StudioSwitchView(on: on, action: toggle)
                    .disabled(!enabled)
                    .accessibilityLabel(title)
            }
            Text(detail)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { StudioCardView(radius: 18) }
    }
}

/// The system's AirPlay button, in Studio's greys
/// (Yingxia's `StudioRoutePicker`).
private struct StudioRoutePickerView: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = UIColor(white: 0.3, alpha: 1)
        view.activeTintColor = UIColor(red: 0.93, green: 0.2, blue: 0.2, alpha: 1)
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}

/// The light ground, lit from the top left (Yingxia's
/// `StudioBackdrop`).
private struct StudioBackdropView: View {
    var body: some View {
        ZStack {
            Color(red: 0.925, green: 0.925, blue: 0.94)
            RadialGradient(colors: [.white.opacity(0.85), .white.opacity(0)], center: .init(x: 0.3, y: 0.15), startRadius: 0, endRadius: 900)
            RadialGradient(colors: [Color(red: 0.86, green: 0.86, blue: 0.92).opacity(0.7), .clear], center: .init(x: 0.85, y: 0.95), startRadius: 0, endRadius: 700)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// The time large, minutes in black and the seconds in grey,
/// as a clock face shows the hour and minutes (Yingxia's
/// `StudioTime`, default size 100).
private struct StudioTimeView: View {
    let seconds: Double
    var size: CGFloat = 100

    var body: some View {
        let total = Int(max(0, seconds.isFinite ? seconds : 0).rounded(.down))
        (Text("\(total / 60)").foregroundColor(Color(white: 0.07))
            + Text(String(format: ":%02d", total % 60)).foregroundColor(Color(white: 0.6)))
            .font(.system(size: size, weight: .semibold))
            .monospacedDigit()
            .tracking(-size * 0.045)
            .lineLimit(1)
            .contentTransition(.numericText())
            .accessibilityLabel(formatTime(seconds))
    }
}

/// A raised white card (Yingxia's `StudioCard`).
private struct StudioCardView: View {
    let radius: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(LinearGradient(colors: [Color(white: 0.995), Color(white: 0.965)], startPoint: .top, endPoint: .bottom))
            .shadow(color: .black.opacity(0.07), radius: 16, y: 8)
            .shadow(color: .white.opacity(0.9), radius: 4, x: -2, y: -2)
    }
}

/// A raised round knob (Yingxia's `StudioKnob`).
private struct StudioKnobView: View {
    let diameter: CGFloat

    var body: some View {
        Circle()
            .fill(LinearGradient(colors: [Color(white: 1), Color(white: 0.93)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: diameter, height: diameter)
            .shadow(color: .black.opacity(0.12), radius: 6, x: 2, y: 4)
            .shadow(color: .white, radius: 4, x: -2, y: -2)
    }
}

/// A round button on a knob (Yingxia's `StudioRoundButton`,
/// without the hover state: no pointer on an iPhone).
private struct StudioRoundButtonView: View {
    let symbol: String
    let label: String
    var diameter: CGFloat = 54
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: diameter / 3, weight: .semibold))
                .foregroundStyle(Color(white: 0.07))
                .opacity(enabled ? 0.8 : 0.3)
                .frame(width: diameter, height: diameter)
                .background { StudioKnobView(diameter: diameter) }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// A red switch, as on an alarm (Yingxia's `StudioSwitch`).
private struct StudioSwitchView: View {
    let on: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Capsule()
                .fill(on ? Color(red: 0.93, green: 0.2, blue: 0.2) : Color(white: 0.84))
                .frame(width: 44, height: 26)
                .overlay(alignment: on ? .trailing : .leading) {
                    Circle().fill(.white).padding(3).shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                }
                .opacity(enabled ? 1 : 0.4)
                .animation(.spring(response: 0.3, dampingFraction: 0.75), value: on)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Value noise in four octaves, each at twice the frequency and half the amplitude.
/// (Yingxia's `HeroNoise`, GPL-3.0, verbatim — the studio wave's
/// noise, as in `StudioWaveform.wave`.)
enum HeroNoise {
    static func fbm(_ x: Float, _ y: Float, _ z: Float) -> Float {
        var sum: Float = 0, amplitude: Float = 0.5, frequency: Float = 1
        for octave in 0..<4 {
            let shift = Float(octave) * 19.19
            sum += amplitude * value(x * frequency + shift, y * frequency - shift, z * frequency + shift)
            amplitude *= 0.5
            frequency *= 2
        }
        return sum / 0.9375
    }

    private static func value(_ x: Float, _ y: Float, _ z: Float) -> Float {
        let fx = x.rounded(.down), fy = y.rounded(.down), fz = z.rounded(.down)
        let ix = Int32(fx), iy = Int32(fy), iz = Int32(fz)
        var tx = x - fx, ty = y - fy, tz = z - fz
        tx = tx * tx * (3 - 2 * tx); ty = ty * ty * (3 - 2 * ty); tz = tz * tz * (3 - 2 * tz)
        let a = lattice(ix, iy, iz) + (lattice(ix &+ 1, iy, iz) - lattice(ix, iy, iz)) * tx
        let b = lattice(ix, iy &+ 1, iz) + (lattice(ix &+ 1, iy &+ 1, iz) - lattice(ix, iy &+ 1, iz)) * tx
        let c = lattice(ix, iy, iz &+ 1) + (lattice(ix &+ 1, iy, iz &+ 1) - lattice(ix, iy, iz &+ 1)) * tx
        let d = lattice(ix, iy &+ 1, iz &+ 1) + (lattice(ix &+ 1, iy &+ 1, iz &+ 1) - lattice(ix, iy &+ 1, iz &+ 1)) * tx
        let near = a + (b - a) * ty, far = c + (d - c) * ty
        return near + (far - near) * tz
    }

    /// A steady random number, 0 to 1, for a lattice point.
    @inline(__always) static func lattice(_ x: Int32, _ y: Int32, _ z: Int32) -> Float {
        var h = UInt32(bitPattern: x &* 374_761_393) &+ UInt32(bitPattern: y &* 668_265_263) &+ UInt32(bitPattern: z &* 1_440_662_683)
        h = (h ^ (h >> 13)) &* 1_274_126_177
        h ^= h >> 16
        return Float(h & 0xFFFFFF) * (1 / Float(0xFFFFFF))
    }
}

/// The song as a wave of dots, lyrics over it
/// (Yingxia's `StudioWaveform` for the phone: lyric lines
/// 2, lyrics height 70, current line 16, minimum wave 40,
/// inset 14, no times row). The dots are drawn on a Canvas
/// with Yingxia's wave math (`HeroNoise.fbm` for the noise,
/// same taper/ripple/reach) instead of the Metal `heroDots`
/// shader (iOS 17+ `Shader`, not usable at the iOS 16
/// deployment target); there is no audio-level tap, so the
/// wave moves at a middling height while playing and is a
/// flat line of dots while paused — which is also what
/// Yingxia's wave does for an HLS stream, whose tap reads
/// nothing. Dots left of the playhead are ink, the rest
/// light. Drag across it to seek.
private struct StudioWaveformView: View {
    let player: PlayerViewModel
    @State private var dragging: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The line before and the one being sung, the
            // current one taking two lines; the album when
            // there is no lyric (Yingxia `StudioWaveform`,
            // `App/MusicStudioSkin.swift:309-311` at 903fe33:
            // lines 2, before 1, size 13, current 16).
            MusicSkinLyrics(player: player, lines: 2, before: 1, size: 13, currentSize: 16,
                            lit: Color(white: 0.07), dim: Color(white: 0.6),
                            empty: player.currentTrack?.album ?? L.string("lyrics.none"))
                .frame(height: 70, alignment: .top)
                .clipped()
            GeometryReader { proxy in
                let size = proxy.size
                let progress = player.duration > 0 ? CGFloat(min(1, max(0, (dragging ?? player.currentTime) / player.duration))) : 0
                waveCanvas(size: size, progress: progress)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard player.duration > 0 else { return }
                        dragging = player.duration * Double(min(1, max(0, value.location.x / max(1, size.width))))
                    }
                    .onEnded { _ in
                        if let dragging { player.seek(to: dragging) }
                        dragging = nil
                    })
            }
            .frame(minHeight: 40, maxHeight: .infinity)
            .padding(.top, 2)
        }
        .padding(14)
        .background { StudioCardView(radius: 26) }
    }

    /// Dots in a band about the middle row, shaped by a
    /// taper, a travelling ripple and a slow drift (Yingxia's
    /// `wave`, without HeroNoise).
    private func waveCanvas(size: CGSize, progress: CGFloat) -> some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !player.isPlaying)) { context in
            let time = Float(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600))
            let loud: Float = player.isPlaying ? 0.55 : 0
            Canvas { ctx, canvasSize in
                let pitch: CGFloat = 7
                let cols = max(1, Int(canvasSize.width / pitch))
                let rows = max(1, Int(canvasSize.height / pitch))
                let middle = Float(rows - 1) / 2
                for col in 0..<cols {
                    let x = cols > 1 ? Float(col) / Float(cols - 1) : 0.5
                    let taper = powf(sinf(.pi * x), 0.6)
                    let noise = HeroNoise.fbm(x * 4, time * 0.6, 0.5)
                    let ripple = 0.5 + 0.5 * sinf(x * 18 - time * 4)
                    let reach = max(0.5, loud * taper * (0.2 + 0.6 * noise + 0.5 * ripple) * (middle + 0.5) * 1.45)
                    for row in 0..<rows {
                        let off = abs(Float(row) - middle)
                        let inside = min(1, max(0, reach - off + 0.5))
                        guard inside > 0 else { continue }
                        let cx = CGFloat(col) * pitch + pitch / 2
                        let cy = CGFloat(row) * pitch + pitch / 2
                        let dot = 2.8 * CGFloat(inside)
                        let played = CGFloat(col) / CGFloat(max(1, cols - 1)) < progress
                        ctx.fill(
                            Path(ellipseIn: CGRect(x: cx - dot / 2, y: cy - dot / 2, width: dot, height: dot)),
                            with: .color((played ? Color(white: 0.07) : Color(white: 0.8))
                                .opacity(0.6 + 0.4 * Double(inside))))
                    }
                }
            }
            .frame(width: size.width, height: size.height)
        }
    }
}

/// Yingxia's queue popover presentation: a near-white ground
/// and stay-a-popover on the iPhone (instead of adapting to a
/// sheet). Both modifiers are iOS 16.4+, so they apply only
/// where the OS has them; below that the popover keeps its
/// default presentation.
private extension View {
    @ViewBuilder func studioQueuePresentation() -> some View {
        if #available(iOS 16.4, *) {
            self
                .presentationBackground(Color(white: 0.975))
                .presentationCompactAdaptation(.popover)
        } else {
            self
        }
    }
}

/// Up Next in the Studio player's light look: the whole
/// queue, the song playing in red and the ones played
/// greyed, scrolled to the song playing. Tap a song to play
/// it (Yingxia's `StudioQueue`, 360x460).
private struct StudioQueueView: View {
    let player: PlayerViewModel

    var body: some View {
        let tracks = player.queue?.tracks ?? []
        let current = player.queue?.currentIndex ?? 0
        let left = max(0, tracks.count - current - 1)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(L.string("nowplaying.upNext")).font(.system(size: 15, weight: .semibold))
                if left > 0 {
                    Text("\(left)").font(.system(size: 15, weight: .semibold)).monospacedDigit().foregroundStyle(Color(white: 0.55))
                }
                Spacer()
            }
            .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 8)
            if tracks.isEmpty {
                Text(L.string("nowplaying.upNext.empty")).font(.system(size: 13)).foregroundStyle(Color(white: 0.55))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(tracks.enumerated()), id: \.offset) { index, track in
                                queueRow(track, index: index, current: current).id(index)
                            }
                        }
                        .padding(.horizontal, 8).padding(.bottom, 10)
                    }
                    .onAppear { proxy.scrollTo(current, anchor: .top) }
                }
            }
        }
        .frame(width: 360, height: 460)
        .foregroundStyle(Color(white: 0.07))
        .environment(\.colorScheme, .light)
        .studioQueuePresentation()
    }

    private func queueRow(_ track: PlaylistTrack, index: Int, current: Int) -> some View {
        let now = index == current
        return Button { player.playTrack(at: index) } label: {
            HStack(spacing: 12) {
                Group {
                    if now {
                        Image(systemName: player.isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
                            .foregroundStyle(Color(red: 0.93, green: 0.2, blue: 0.2))
                    } else {
                        Text("\(index + 1)").monospacedDigit().foregroundStyle(Color(white: 0.55))
                    }
                }
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .font(.system(size: 14, weight: now ? .semibold : .regular))
                        .foregroundStyle(now ? Color(red: 0.93, green: 0.2, blue: 0.2) : Color(white: 0.07))
                        .lineLimit(1)
                    Text(track.displayArtist ?? L.string("player.unknownArtist"))
                        .font(.system(size: 12))
                        .foregroundStyle(Color(white: 0.55))
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if let duration = track.durationSeconds {
                    Text(formatTime(duration)).font(.system(size: 12)).monospacedDigit().foregroundStyle(Color(white: 0.55))
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 48)
            .opacity(index < current ? 0.5 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The turntable, as the Figma community "Vinyl player
/// component" draws it (Yingxia's `StudioTurntable`, GPL-3.0):
/// a white square body, the song's cover as the record turning
/// once every 12 s while playing, a white tonearm swinging
/// about its base from the outer groove to the inner one
/// through the song, and a volume knob at the lower left. Drag
/// across it to move through the song.
///
/// The Figma layers (VinylBase / VinylArm / VinylOverlay /
/// VinylSpindle / VinylNoise) are Yingxia's rendered PNGs,
/// bundled as loose Resources in 1.0.27 and drawn by
/// `layer()` at Yingxia's exact design coordinates; the arm's
/// swing uses Yingxia's exact triangle (pivot / centre /
/// needle) via `turn(reaching:)`.
private struct StudioTurntableView: View {
    let player: PlayerViewModel
    @Binding var volume: Double
    let side: CGFloat
    @State private var dragging: Double?

    /// The design's units: the body, the box every rendered
    /// layer fills (the body and its shadows), the record's
    /// centre and radius, the arm's pivot and needle where the
    /// design draws it, and the knob's centre.
    /// (Yingxia's `StudioTurntable`, verbatim — including the
    /// Figma layers, which are now bundled PNGs, not shapes:
    /// see `layer()`.)
    private static let body = CGRect(x: 282.829, y: 307.869, width: 563.263, height: 563.263)
    private static let canvas = CGRect(x: 278.376, y: 301.19, width: 574.394, height: 578.847)
    private static let centre = CGPoint(x: 564.461, y: 589.5)
    private static let radius: CGFloat = 147.483
    private static let pivot = CGPoint(x: 761.145, y: 393.65)
    private static let needle = CGPoint(x: 597.536, y: 658.028)
    private static let noise = CGRect(x: 411.281, y: 425.704, width: 306.832, height: 306.832)
    private static let knobPoint = CGPoint(x: 374.607, y: 793.102)
    /// The needle's way across the record (from its centre):
    /// the outer groove when the song starts, the inner one
    /// when it ends, and its rest off the record.
    private static let outer: CGFloat = 138, inner: CGFloat = 48, rest: CGFloat = 180
    /// Degrees a second the record turns.
    private static let spin = 30.0

    private var scale: CGFloat { side / Self.body.width }
    /// A point of the design in this view.
    private func place(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - Self.body.minX) * scale, y: (point.y - Self.body.minY) * scale)
    }

    /// Each layer's picture is cropped to what it draws (Design/vinyl/fit.py): its box, in shares of the canvas. Full-canvas
    /// layers held ~12 MB each while shown, mostly clear pixels (the spindle was 0.2% of its canvas).
    private static let layers: [String: CGRect] = [
        "VinylBase": CGRect(x: 0, y: 0, width: 1, height: 1),
        "VinylArm": CGRect(x: 0.49419, y: 0.10996, width: 0.40244, height: 0.58780),
        "VinylOverlay": CGRect(x: 0.23810, y: 0.24122, width: 0.52033, height: 0.51583),
        "VinylSpindle": CGRect(x: 0.47271, y: 0.47265, width: 0.05110, height: 0.05066),
    ]

    /// One of the rendered layers, in a frame the size of the design's canvas. The arm's is placed by its caller, after it turns.
    /// (Yingxia's `layer`, verbatim except the image lookup:
    /// Yingxia's `Image(name)` reads the app bundle, but this
    /// plugin is a framework, so the PNG is looked up in
    /// `AlohaPluginEntry`'s bundle — see `vinylImage`.)
    @ViewBuilder private func layer(_ name: String, placed: Bool = true) -> some View {
        let box = Self.layers[name] ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        let width = Self.canvas.width * scale, height = Self.canvas.height * scale
        let image = vinylImage(name).resizable().interpolation(.high)
            .frame(width: width * box.width, height: height * box.height)
            .offset(x: width * box.minX, y: height * box.minY)
            .frame(width: width, height: height, alignment: .topLeading)
        if placed {
            image.offset(x: (Self.canvas.minX - Self.body.minX) * scale, y: (Self.canvas.minY - Self.body.minY) * scale)
        } else {
            image
        }
    }

    /// A Figma layer PNG from this framework's bundle (the PNGs
    /// are loose Resources in `AlohaPlugin.framework`,
    /// added in 1.0.27). A missing asset falls back to the plain
    /// `Image(name)` (main bundle), which draws nothing instead
    /// of crashing.
    private func vinylImage(_ name: String) -> Image {
        if let uiImage = UIImage(named: name, in: Bundle(for: AlohaPluginEntry.self), compatibleWith: nil) {
            return Image(uiImage: uiImage)
        }
        return Image(name)
    }

    private static func reach(for fraction: Double) -> CGFloat {
        outer - (outer - inner) * CGFloat(min(1, max(0, fraction)))
    }

    // The needle swings on a circle about the pivot. Against the line from the pivot to the record's centre, the angle that
    // puts it `reach` from that centre follows from the triangle pivot, centre, needle.
    private static var arm: CGFloat { hypot(needle.x - pivot.x, needle.y - pivot.y) }
    private static var span: CGFloat { hypot(centre.x - pivot.x, centre.y - pivot.y) }
    private static var toCentre: Double { atan2(Double(centre.y - pivot.y), Double(centre.x - pivot.x)) }
    private static var drawn: Double { atan2(Double(needle.y - pivot.y), Double(needle.x - pivot.x)) }

    /// The arm's turn from where the design draws it that puts the needle `reach` from the record's centre.
    private static func turn(reaching reach: CGFloat) -> Double {
        let cosine = (arm * arm + span * span - reach * reach) / (2 * arm * span)
        return (toCentre - acos(Double(min(1, max(-1, cosine))))) - drawn
    }

    /// Where in the song the needle would land with the arm
    /// turned toward `point` (in this view).
    private func songFraction(at point: CGPoint) -> Double {
        let design = CGPoint(x: point.x / scale + Self.body.minX, y: point.y / scale + Self.body.minY)
        let off = Self.toCentre - atan2(Double(design.y - Self.pivot.y), Double(design.x - Self.pivot.x))
        let reach = sqrt(max(0, Double(Self.arm * Self.arm + Self.span * Self.span) - 2 * Double(Self.arm * Self.span) * cos(off)))
        return min(1, max(0, (Double(Self.outer) - reach) / Double(Self.outer - Self.inner)))
    }

    var body: some View {
        let total = player.duration
        let fraction = dragging ?? (total > 0 ? player.currentTime / total : 0)
        let down = dragging != nil || player.isPlaying || (player.isResolving && player.currentTrack != nil)
        let turn = Self.turn(reaching: down ? Self.reach(for: fraction) : Self.rest)
        let diameter = Self.radius * 2 * scale
        ZStack(alignment: .topLeading) {
            layer("VinylBase")
            // Every clock in the player stops once it closes, or the closing slide never finishes (see MusicGlassNowPlaying).
            TimelineView(.animation(minimumInterval: 1 / 60, paused: !player.isPlaying)) { _ in
                let seconds = player.player.currentTime().seconds
                recordArtwork(diameter: diameter)
                    .rotationEffect(.degrees((seconds.isFinite ? seconds : 0) * Self.spin))
            }
            .frame(width: diameter, height: diameter)
            .offset(x: place(Self.centre).x - diameter / 2, y: place(Self.centre).y - diameter / 2)
            // The grain, over the cover.
            vinylImage("VinylNoise").resizable()
                .frame(width: Self.noise.width * scale, height: Self.noise.height * scale)
                .offset(x: (Self.noise.minX - Self.centre.x + Self.radius) * scale, y: (Self.noise.minY - Self.centre.y + Self.radius) * scale)
                .frame(width: diameter, height: diameter, alignment: .topLeading)
                .clipShape(Circle())
                .opacity(0.35)
                .blendMode(.plusDarker)
                .offset(x: place(Self.centre).x - diameter / 2, y: place(Self.centre).y - diameter / 2)
            layer("VinylOverlay").blendMode(.multiply)
            layer("VinylSpindle")
            layer("VinylArm", placed: false)
                .rotationEffect(.radians(turn), anchor: UnitPoint(x: (Self.pivot.x - Self.canvas.minX) / Self.canvas.width,
                                                                  y: (Self.pivot.y - Self.canvas.minY) / Self.canvas.height))
                .offset(x: (Self.canvas.minX - Self.body.minX) * scale, y: (Self.canvas.minY - Self.body.minY) * scale)
            volumeKnob()
            // Where the needle is, in the song, while dragging.
            if let dragging {
                Text(formatTime(dragging * total))
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color(white: 0.5))
                    .position(x: side * 0.86, y: side * 0.9)
            }
        }
        .frame(width: side, height: side, alignment: .topLeading)
        .compositingGroup()
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 2)
            .onChanged { value in dragging = songFraction(at: value.location) }
            .onEnded { value in
                if total > 0 { player.seek(to: songFraction(at: value.location) * total) }
                dragging = nil
            })
        .animation(dragging == nil ? .spring(response: 0.8, dampingFraction: 0.86) : nil, value: turn)
        .accessibilityElement()
        .accessibilityLabel(L.string("studio.dragToSeek"))
        .accessibilityValue(formatTime(fraction * total))
    }

    /// The cover as the record; a dark disc when there is
    /// none.
    private func recordArtwork(diameter: CGFloat) -> some View {
        Group {
            // (1.0.81) A cached song's own cover file first —
            // Yingxia `PosterLoader`
            // (`App/GlassKit.swift:1471`).
            if let cover = player.currentTrack?.coverURL {
                SavedCoverImage(remote: cover, local: player.currentLocalCoverURL) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color(red: 0.1, green: 0.1, blue: 0.1)
                }
            } else {
                Color(red: 0.1, green: 0.1, blue: 0.1)
            }
        }
        .frame(width: diameter, height: diameter)
        .clipShape(Circle())
    }

    /// The knob is the volume: its ticks light up to it, a
    /// mark on the cap points at it, and turning it (drag
    /// around it) sets it. (Yingxia's `volumeKnob`, verbatim:
    /// the cap itself is the VinylBase layer, so there is no
    /// reconstructed cap circle here — 1.0.26 drew one because
    /// the layer was missing.)
    private func volumeKnob() -> some View {
        let middle = place(Self.knobPoint)
        let level = min(1, max(0, volume))
        let hit = 52 * scale
        return ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                for index in 0...6 {
                    let degrees = Double(index) * 15
                    let lit = index == 0 || degrees <= level * 90 + 0.5
                    // As the design colours them: the last red,
                    // the rest grey, and black for those the
                    // volume reaches.
                    let color = index == 6 ? Color(red: 0.92, green: 0.36, blue: 0.36) : lit ? Color.black : Color(red: 0.67, green: 0.67, blue: 0.66)
                    let tick = CGRect(x: -1.113 * scale, y: -46.72 * scale, width: 2.226 * scale, height: 6.679 * scale)
                    let turn = CGAffineTransform(translationX: middle.x, y: middle.y).rotated(by: degrees * .pi / 180)
                    context.fill(Path(tick).applying(turn), with: .color(color.opacity(index == 6 && !lit ? 0.55 : 1)))
                }
                // The mark on the cap.
                let markAngle = level * .pi / 2
                let mark = CGPoint(x: middle.x + 12 * scale * CGFloat(sin(markAngle)), y: middle.y - 12 * scale * CGFloat(cos(markAngle)))
                let dot = 3.4 * scale
                context.fill(Path(ellipseIn: CGRect(x: mark.x - dot / 2, y: mark.y - dot / 2, width: dot, height: dot)),
                             with: .color(Color(white: 0.45)))
            }
            .allowsHitTesting(false)
            Color.clear
                .frame(width: hit * 2, height: hit * 2)
                .contentShape(Circle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    let dx = value.location.x - hit, dy = value.location.y - hit
                    guard hypot(dx, dy) > 5 * scale else { return }
                    let degrees = atan2(Double(dx), Double(-dy)) * 180 / .pi
                    volume = degrees < 0 ? (degrees < -90 ? 1 : 0) : min(1, degrees / 90)
                })
                .offset(x: middle.x - hit, y: middle.y - hit)
                .accessibilityElement()
                .accessibilityLabel(L.string("player.volume"))
                .accessibilityValue("\(Int((level * 100).rounded()))%")
                .accessibilityAdjustableAction { direction in
                    volume = min(1, max(0, volume + (direction == .increment ? 0.1 : -0.1)))
                }
        }
        .frame(width: side, height: side, alignment: .topLeading)
    }
}

// MARK: - Turntable skin (free, 2D)

/// Yingxia's `MusicTurntableNowPlaying` (GPL-3.0), as close as
/// a 2D plugin gets: the chrome is Yingxia's verbatim — the
/// header (close + lyrics/records toggles + menu), the bottom
/// panel in portrait (title 21 bold, scrubber, transport
/// 26/72, route picker + repeat, gradient, NO glass) and the
/// single glass bar in landscape (68pt, radius 24, title
/// column 150, transport 17/44, scrubber, repeat, route
/// picker), the backdrop (near-black + tint radial + bottom
/// fade), the lyrics panel (left column wide, full-screen
/// scrim portrait), the records/lyrics/deck switch in the
/// header (mutually exclusive, remembered in
/// `music.turntable.panel`). The 3D stage itself is Yingxia's
/// `TurntableStage` + `GLBModel` ported verbatim (1.0.27,
/// `TurntableStage.swift`), with the `turntable.glb` model
/// bundled as a loose resource; if the model fails to load
/// one line of text says so instead of the stage (1.0.33 —
/// the view is mounted only once the stage exists; never a
/// substitute disc).
/// `wide` is the CONTAINER's aspect (`size.width >
/// size.height`) — 1.0.25 branched on the MIDDLE remainder's
/// aspect, which is wide-and-short in portrait, so portrait
/// showed the landscape layout; and the disc was sized to the
/// remainder after ~350pt of fixed chrome, so it came out
/// ~30pt in landscape.
/// What the stage follows: when any of it changes, the stage hears.
/// (Yingxia's `TurntableSync`, adapted: the player is the plugin's `PlayerViewModel`, the
/// queue ids are the director's `"offset:videoId"` ids, and the panel is the skin's
/// `music.turntable.panel` value read as browsing/lyrics.)
extension TurntableDeck {
    /// The deck's name in the Record Player menu.
    /// (Yingxia `MusicTurntableSkin.swift:639-648`.)
    var name: String {
        switch self {
        case .classic: L.string("turntable.deck.classic")
        case .walnut: L.string("turntable.deck.walnut")
        case .graphite: L.string("turntable.deck.graphite")
        }
    }
}

private struct TurntableSync: Equatable {
    let queue: [String]
    let index: Int?
    let playing: Bool
    let progress: Double
    let size: CGSize
    let top: CGFloat
    let bottom: CGFloat
    let browsing: Bool
    let lyrics: Bool
    /// The deck on the stage, once it has been built; another deck is another stage, to be told everything again.
    /// (Yingxia `TurntableSync.deck`, `MusicTurntableSkin.swift:662`.)
    let deck: TurntableDeck?

    @MainActor init(player: PlayerViewModel, size: CGSize, top: CGFloat, bottom: CGFloat, browsing: Bool, lyrics: Bool, deck: TurntableDeck?) {
        queue = player.queue?.tracks.enumerated().map { TurntableStageDirector.id($0.offset, $0.element) } ?? []
        index = player.queue?.currentIndex
        playing = player.isPlaying
        // Fine enough for the arm, coarse enough not to sync on every tick.
        let duration = player.duration
        let fraction = duration > 0 ? max(0, min(1, player.currentTime / duration)) : 0
        progress = (fraction * 400).rounded() / 400
        self.size = size
        self.top = top
        self.bottom = bottom
        self.browsing = browsing
        self.lyrics = lyrics
        self.deck = deck
    }
}

struct TurntableSkinView: View {
    let player: PlayerViewModel
    /// Yingxia's `moreMenu`, passed in from the parent (1.0.34): the same full menu every skin gets.
    /// (1.0.45) The concrete `NowPlayingMoreMenu` again — Yingxia's plain SwiftUI `Menu`. The 1.0.44
    /// UIKit replacement is gone: the player is `@Observable` now, so the parent body that builds
    /// this menu does not re-run on playback ticks and the menu value is never re-created (see
    /// `NowPlayingMoreMenu` for the mechanism).
    let menu: NowPlayingMoreMenu
    /// Yingxia's `TurntableDirector` panel state: records and
    /// lyrics are mutually exclusive, both off = deck only.
    /// Default records (Yingxia: `browsing = true`).
    @AppStorage("music.turntable.panel") private var panelState = "records"
    /// The viewer's deck pick, persisted under Yingxia's key with Yingxia's
    /// standard (walnut) until picked (`TurntableDeck.key` / `.standard`,
    /// `TurntableStage.swift:42-46`; Yingxia reads it with `@StoredSetting`,
    /// `MusicTurntableSkin.swift:250` — `@AppStorage` on the raw value is the
    /// plugin's equivalent).
    @AppStorage(TurntableDeck.key) private var deckRaw = TurntableDeck.standard.rawValue
    private var deck: TurntableDeck { TurntableDeck(rawValue: deckRaw) ?? .standard }
    private var deckBinding: Binding<TurntableDeck> {
        Binding(get: { deck }, set: { deckRaw = $0.rawValue })
    }
    /// The cover's average colour, for the backdrop tint
    /// (Yingxia: `PosterPalette.average`, animated 0.8s).
    @StateObject private var averageColor = CoverAverageColor()
    /// Yingxia's `TurntableDirector`, owned by the skin (Yingxia's `MusicTurntableNowPlaying`
    /// holds it in `@State`): the stage is built for the picked deck once the
    /// skin appears, rebuilt when the pick changes, and gone with the skin.
    /// The 3D view is mounted only once a stage exists.
    @StateObject private var director = TurntableStageDirector()
    /// The header/footer heights, measured from the chrome
    /// itself (Yingxia's `measure`): the lyrics panel's
    /// top/bottom padding.
    @State private var topInset: CGFloat = 0
    @State private var bottomInset: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            // Yingxia: `wide = size.width > size.height` on the
            // outer reader's size — the CONTAINER, never the
            // middle remainder (1.0.25's bug).
            let wide = size.width > size.height
            // Yingxia: the scene fills the screen on a phone, under the status bar, the
            // notch and the home bar: the stage, its caption and the room the controls
            // leave are all worked out on that whole screen, not the safe area.
            let insets = proxy.safeAreaInsets
            let screen = CGSize(width: size.width + insets.leading + insets.trailing,
                                height: size.height + insets.top + insets.bottom)
            ZStack {
                backdrop
                // Yingxia's 3D stage, full-screen under the
                // chrome (1.0.27): its aspect/height come from
                // its own bounds and the deck framing assumes
                // full-screen bounds, so it must NOT sit in
                // the middle VStack remainder. Mounted only once
                // built (1.0.33): while it loads nothing takes
                // its place; if the model can't be read, one
                // line of text says so — never a substitute
                // disc, never a crash.
                if let stage = director.stage {
                    TurntableStageView(director: director, stage: stage, active: true, pace: director.pace,
                                       browsing: panelState == "records",
                                       recordsPerPoint: 1.0 / Double(max(40, size.height * (wide ? 0.11 : 0.08))),
                                       scroll: { director.scroll(by: $0) },
                                       endScroll: { director.endScroll(velocity: $0) },
                                       tap: { director.tap($0, player: player) })
                        .ignoresSafeArea()
                } else if director.failed {
                    Text(L.string("turntable.load.failed"))
                        .foregroundStyle(.secondary)
                }
                caption(screen: screen, insets: insets, wide: wide)
                if panelState == "lyrics" && !wide {
                    lyricsOverlay(top: topInset, bottom: bottomInset)
                }
                if panelState == "lyrics" && wide {
                    lyricsView
                        .frame(width: min(560, size.width * 0.4))
                        .padding(.leading, max(28, size.width * 0.05))
                        .padding(.top, topInset)
                        .padding(.bottom, bottomInset)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                VStack(spacing: 0) {
                    phoneHeader(wide: wide)
                        .measure($topInset, extra: 0, includesSafeArea: true)
                    Spacer(minLength: 0)
                    if wide {
                        phoneBar
                            .padding(.horizontal, 12)
                            .padding(.bottom, 6)
                            .measure($bottomInset, extra: 6, includesSafeArea: true)
                    } else {
                        phonePanel
                            .measure($bottomInset, extra: 0, includesSafeArea: true)
                    }
                }
            }
            // Yingxia's `TurntableSync`: the stage hears only when what it follows changes
            // — never from the representable's own update path (1.0.33).
            .onChange(of: TurntableSync(player: player, size: screen, top: topInset, bottom: bottomInset,
                                        browsing: panelState == "records", lyrics: panelState == "lyrics",
                                        deck: director.stage?.kind)) { _ in
                director.sync(player, size: screen, top: topInset, bottom: bottomInset, panel: panelState)
            }
            // `.onChange(of:initial:)` is iOS 17 and the deployment target is iOS 16, so
            // the first sync runs here instead; `sync` no-ops while the stage is nil, and
            // the `deck` flip above re-syncs the moment a stage lands.
            .onAppear {
                director.sync(player, size: screen, top: topInset, bottom: bottomInset, panel: panelState)
            }
        }
        .foregroundStyle(.white)
        .tint(.white)
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        .task(id: deck) { await director.load(deck) }
        .onAppear {
            averageColor.load(url: player.currentCoverURL)
        }
        .onChange(of: player.currentTrack?.videoId) { _ in
            averageColor.load(url: player.currentCoverURL)
        }
    }

    // MARK: Backdrop

    /// Yingxia's backdrop: near-black, the cover tint radial
    /// (centre 0.62, 0.32, to 900) and a black fade at the
    /// foot, with the loading animation's dots across it in
    /// the cover's colour (Yingxia `MusicTurntableSkin.backdrop`,
    /// `App/Turntable/MusicTurntableSkin.swift:312-321`).
    private var backdrop: some View {
        ZStack {
            Color(white: 0.04)
            TurntableDots(tint: tint, playing: player.isPlaying)
            RadialGradient(
                colors: [tint.opacity(0.55), tint.opacity(0.16), .clear],
                center: UnitPoint(x: 0.62, y: 0.32),
                startRadius: 0, endRadius: 900
            )
            LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
        }
        .ignoresSafeArea()
    }

    private var tint: Color { averageColor.color }

    // MARK: The shelf's caption

    /// Under the sleeve in front: its song, and where it is in the queue; a hint to tap it, or that it's playing.
    /// `screen`: the scene's whole size; `insets`: how far the safe area this is laid out in sits inside it.
    /// (Yingxia `MusicTurntableSkin.caption`, `App/Turntable/MusicTurntableSkin.swift:327-372`.)
    @ViewBuilder private func caption(screen: CGSize, insets: EdgeInsets, wide: Bool) -> some View {
        let index: Int = director.focused
        if let track = director.record(index), let stage = director.stage {
            captionTimeline(track: track, index: index, stage: stage, screen: screen, insets: insets, wide: wide)
        }
    }

    private func captionTimeline(
        track: PlaylistTrack,
        index: Int,
        stage: TurntableStage,
        screen: CGSize,
        insets: EdgeInsets,
        wide: Bool
    ) -> some View {
        // Read every frame from the scene, so it slides and fades with the shelf.
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: director.pace != .moving)) { _ in
            captionFrame(track: track, index: index, stage: stage, screen: screen, insets: insets, wide: wide)
        }
    }

    private func captionFrame(
        track: PlaylistTrack,
        index: Int,
        stage: TurntableStage,
        screen: CGSize,
        insets: EdgeInsets,
        wide: Bool
    ) -> some View {
        let place: (x: Double, y: Double, width: Double, alpha: Double) = stage.captionPoint()
        let placeWidth: CGFloat = CGFloat(place.width)
        let scaledWidth: CGFloat = placeWidth * screen.width
        let minimumWidth: CGFloat = max(120, scaledWidth)
        let width: CGFloat = min(screen.width * 0.4, minimumWidth)
        let playing: Bool = index == player.queue?.currentIndex
        let offsetX: CGFloat = CGFloat(place.x) * screen.width - insets.leading - width / 2
        let offsetY: CGFloat = CGFloat(place.y) * screen.height - insets.top + 6
        return captionCard(
            track: track,
            index: index,
            playing: playing,
            wide: wide,
            width: width,
            offsetX: offsetX,
            offsetY: offsetY,
            alpha: place.alpha
        )
    }

    private func captionCard(
        track: PlaylistTrack,
        index: Int,
        playing: Bool,
        wide: Bool,
        width: CGFloat,
        offsetX: CGFloat,
        offsetY: CGFloat,
        alpha: Double
    ) -> some View {
        captionText(track: track, index: index, playing: playing, wide: wide)
            .multilineTextAlignment(.center)
            .frame(width: width)
            .contentShape(.rect)
            .onTapGesture { director.play(index, player: player) }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(L.string("turntable.caption.records"))
            .accessibilityValue("\(track.title), \(track.displayArtist ?? "")")
            .accessibilityHint(L.string(playing ? "nowplaying.playingNow" : "turntable.caption.tapToPlay"))
            .accessibilityAdjustableAction { direction in
                director.focus(index + (direction == .increment ? 1 : -1))
            }
            .accessibilityAction { director.play(index, player: player) }
            // Centred on its point, in a frame the size of the view: never wider than the view, whatever it holds.
            .offset(x: offsetX, y: offsetY)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .opacity(alpha)
            // Yingxia: `.allowsHitTesting(director.browsing)` — the director's flag is private here, so the
            // panel state stands in for it (records out = browsing).
            .allowsHitTesting(panelState == "records")
    }

    private func captionText(track: PlaylistTrack, index: Int, playing: Bool, wide: Bool) -> some View {
        let titleSize: CGFloat = wide ? 15 : 14
        return VStack(spacing: 3) {
            Text(track.title)
                .font(.system(size: titleSize, weight: .semibold))
                .lineLimit(1)
            Text(track.displayArtist ?? "")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.65))
                .lineLimit(1)
            captionStatus(index: index, playing: playing)
        }
    }

    private func captionStatus(index: Int, playing: Bool) -> some View {
        HStack(spacing: 5) {
            if playing {
                Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                    .symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
                Text(L.string("nowplaying.playingNow"))
            } else {
                Text(String(format: L.string("turntable.caption.position"), index + 1, director.count))
                Text("·")
                Text(L.string("turntable.caption.tapToPlay"))
            }
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.white.opacity(0.5))
        .padding(.top, 2)
    }

    // MARK: Header

    /// Yingxia's `phoneHeader` (`MusicTurntableSkin.swift:514-535`): close,
    /// lyrics + records toggles, the deck menu, menu — 40pt glass circles
    /// (the toggle glyphs sit in 32pt frames). Padding horizontal
    /// wide ? 12 : 18, top wide ? 4 : 8.
    private func phoneHeader(wide: Bool) -> some View {
        HStack(spacing: 12) {
            Button { player.closeNowPlaying() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .glassSurface(.regular, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L.string("player.close"))
            Spacer()
            headerToggleButton(symbol: panelState == "lyrics" ? "quote.bubble.fill" : "quote.bubble", label: L.string("lyrics.title"), isSelected: panelState == "lyrics") {
                withAnimation { panelState = panelState == "lyrics" ? "deck" : "lyrics" }
            }
            headerToggleButton(symbol: panelState == "records" ? "square.stack.3d.down.forward.fill" : "square.stack.3d.down.forward", label: L.string("turntable.panel.rack"), isSelected: panelState == "records") {
                withAnimation { panelState = panelState == "records" ? "deck" : "records" }
            }
            deckButton(size: 16).frame(width: 40, height: 40).glassSurface(.regular, in: Circle())
            // The passed-in menu (Yingxia's `moreMenu`),
            // built once by the parent.
            menu
                .frame(width: 40, height: 40)
                .glassSurface(.regular, in: Circle())
        }
        .padding(.horizontal, wide ? 12 : 18)
        .padding(.top, wide ? 4 : 8)
    }

    /// Yingxia's shared small header button: the glyph at
    /// 16pt in a 32pt frame, the glass circle on the button
    /// itself.
    private func headerToggleButton(symbol: String, label: String, isSelected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .frame(width: 32, height: 32)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .glassSurface(.regular, in: Circle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Which record player stands on the stage: a menu of the decks, beside
    /// Lyrics and Records. (Yingxia `deckButton`,
    /// `MusicTurntableSkin.swift:468-489`; `Menu` there is the view's own
    /// parameter, here the passed-in menu is a concrete type, so plain
    /// `Menu` is already SwiftUI's.)
    private func deckButton(size: CGFloat) -> some View {
        Menu {
            Picker(L.string("turntable.deck"), selection: deckBinding) {
                ForEach(TurntableDeck.allCases, id: \.self) { Text($0.name).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: "record.circle")
                .font(.system(size: size, weight: .medium)).frame(width: size * 2, height: size * 2).contentShape(.rect)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .accessibilityLabel(L.string("turntable.deck"))
        .accessibilityValue(deck.name)
        .accessibilityIdentifier("music.turntable.deck")
    }

    // MARK: Stage (2D)

    /// The middle between header and bottom panel: the disc,
    /// the rack, or — wide with lyrics — the lyrics column
    /// beside the disc. Portrait lyrics is a full-screen
    /// overlay instead (see `lyricsOverlay`).
    @ViewBuilder
    /// The lyrics lines (Yingxia's `MusicNowPlayingLyrics`,
    /// 28pt — the same panel as the standard page, not the
    /// 22pt standalone lyrics page).
    private var lyricsView: some View {
        Group {
            if let store = player.lyricsStore, player.currentTrack != nil {
                LyricsPanelView(store: store, player: player, fontSize: 28)
            } else {
                // Yingxia's turntable lyrics are the standard
                // panel (`MusicNowPlayingLyrics`,
                // `MusicTurntableSkin.swift:427-437`), whose
                // no-lyrics state is an `EmptyResults`
                // (`MusicNowPlayingPanels.swift:67`).
                emptyState(symbol: "quote.bubble", title: L.string("lyrics.none"), message: L.string("lyrics.noneMessage"),
                           settings: player.themeSettings)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Yingxia's tall lyrics panel: a full-screen overlay
    /// with a black 0.62 scrim, clearing the header and the
    /// bottom panel by their measured heights.
    private func lyricsOverlay(top: CGFloat, bottom: CGFloat) -> some View {
        lyricsView
            .padding(.horizontal, 24)
            .padding(.top, top)
            .padding(.bottom, bottom)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background { Color.black.opacity(0.62).ignoresSafeArea() }
            .transition(.opacity)
    }

    // MARK: Bottom — portrait panel / landscape bar

    /// Yingxia's `phonePanel`: upright, NO glass — a gradient
    /// only. Title 21 bold / byline 15, scrubber, transport
    /// 26/72, route picker + shuffle + repeat.
    private var phonePanel: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(player.currentTrack?.title ?? "")
                        .font(.system(size: 21, weight: .bold))
                        .lineLimit(1)
                    Text(turntableByline)
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                LikeCurrentButton(player: player, size: 20, frame: 40, off: .white.opacity(0.8)) {
                    Circle().fill(.clear).glassSurface(.regular, in: Circle())
                }
            }
            SeekBar(player: player)
            transport(size: 26, play: 72)
            HStack {
                TurntableRoutePicker()
                    .frame(width: 36, height: 36)
                    .accessibilityLabel(L.string("nowplaying.airPlay"))
                Spacer()
                shuffleButton
                repeatButton
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 18)
        .padding(.bottom, 12)
        .background {
            LinearGradient(colors: [.clear, .black.opacity(0.45), .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        }
    }

    /// Yingxia's `phoneBar`: one glass bar, 68pt, radius 24.
    /// Title column 150, transport 17/44, scrubber, shuffle,
    /// repeat, route picker.
    private var phoneBar: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(player.currentTrack?.title ?? "")
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                Text(turntableByline)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(width: 150, alignment: .leading)
            transport(size: 17, play: 44)
            SeekBar(player: player)
                .frame(maxWidth: .infinity)
                .padding(.top, 14)
            LikeCurrentButton(player: player, size: 16, frame: 36, off: .white.opacity(0.55))
            shuffleButton
            repeatButton
            TurntableRoutePicker()
                .frame(width: 32, height: 32)
                .accessibilityLabel(L.string("nowplaying.airPlay"))
        }
        .padding(.horizontal, 18)
        .frame(height: 68)
        .glassSurface(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    /// Yingxia's `MusicSkinParts.byline`: "Artist — Album".
    private var turntableByline: String {
        [player.currentTrack?.displayArtist, player.currentTrack?.album]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
    }

    /// Yingxia's `transport`: spacing size * 0.9, prev/next
    /// in size * 1.6 frames, the play button at `play`.
    private func transport(size: CGFloat, play: CGFloat) -> some View {
        HStack(spacing: size * 0.9) {
            Button { player.previousTrack() } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: size))
                    .frame(width: size * 1.6, height: size * 1.6)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            // Yingxia disables Previous when there is no queue
            // at all (`MusicTurntableSkin.swift:343-360`).
            .disabled(player.queue == nil)
            .accessibilityLabel(L.string("player.previous"))
            playButton(diameter: play)
            Button { player.nextTrack() } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: size))
                    .frame(width: size * 1.6, height: size * 1.6)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(player.queue?.hasNext != true)
            .accessibilityLabel(L.string("player.next"))
        }
    }

    /// Yingxia's `MusicSkinPlayButton`: white fill, black ink.
    /// The glyph is diameter x 0.36 bold, nudged right by
    /// diameter x 0.03 while it shows play.
    private func playButton(diameter: CGFloat) -> some View {
        Button {
            if player.errorKey != nil {
                player.retryCurrentTrack()
            } else {
                player.togglePlayPause()
            }
        } label: {
            Group {
                if player.isResolving && !player.isPlaying && player.errorKey == nil {
                    // While a channel is found and nothing plays yet: the app's breathing dots take the ink;
                    // Classic keeps a spinner (Yingxia `MusicSkinPlayButton`, `App/MusicPlayerSkins.swift:436-485`).
                    if LoadingStyle.isClassic {
                        ProgressView()
                            .tint(.black)
                    } else {
                        BreathingDots(size: diameter * 0.36, color: .black)
                    }
                } else {
                    Image(systemName: player.errorKey != nil ? "arrow.clockwise" : (player.isPlaying ? "pause.fill" : "play.fill"))
                        .font(.system(size: diameter * 0.36, weight: .bold))
                        .foregroundStyle(.black)
                        .offset(x: !player.isPlaying && player.errorKey == nil ? diameter * 0.03 : 0)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: diameter, height: diameter)
            .background(.white, in: Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L.string(player.isPlaying ? "player.pause" : "player.play"))
    }

    /// Yingxia's repeat button: 16pt semibold, white (0.55
    /// when off), 36pt frame.
    private var repeatButton: some View {
        Button { player.cycleRepeatMode() } label: {
            Image(systemName: player.queue?.repeatMode == .one ? "repeat.1" : "repeat")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle((player.queue?.repeatMode ?? .off) == .off ? .white.opacity(0.55) : .white)
                .frame(width: 36, height: 36)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L.string("nowplaying.menu.repeat"))
        .accessibilityValue(repeatLabel)
    }

    /// Yingxia's shuffle button (1.0.113, #5728 /
    /// `App/Turntable/MusicTurntableSkin.swift:565-574` at
    /// HEAD 903fe33): 16pt semibold, white (0.55 when off),
    /// 36pt frame, selected trait while shuffling. It sits
    /// before Repeat in both the portrait panel (`:591`) and
    /// the landscape bar (`:544`); it is a transport toggle,
    /// not an item in the shared "..." more menu.
    private var shuffleButton: some View {
        Button { player.toggleShuffle() } label: {
            Image(systemName: "shuffle")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(player.queue?.isShuffling == true ? .white : .white.opacity(0.55))
                .frame(width: 36, height: 36)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L.string("nowplaying.shuffle"))
        .accessibilityAddTraits(player.queue?.isShuffling == true ? .isSelected : [])
    }

    private var repeatLabel: String {
        switch player.queue?.repeatMode ?? .off {
        case .off: return L.string("nowplaying.repeat.off")
        case .all: return L.string("nowplaying.repeat.all")
        case .one: return L.string("nowplaying.repeat.one")
        }
    }
}

/// Yingxia's `measure`: report a view's height (+ `extra`, +
/// its safe-area insets when asked) into a binding, so the
/// lyrics panel knows how much room the chrome leaves.
private extension View {
    func measure(_ height: Binding<CGFloat>, extra: CGFloat, includesSafeArea: Bool) -> some View {
        background {
            GeometryReader { proxy in
                let value = proxy.size.height + extra + (includesSafeArea ? proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom : 0)
                Color.clear
                    .onAppear { height.wrappedValue = value }
                    .onChange(of: value) { height.wrappedValue = $0 }
            }
        }
    }
}

