// MARK: - Full-screen Now Playing (1.0.26 faithful port)
//
// The standard page is a line-for-line port of Yingxia's
// `MusicNowPlayingScreen.standard` (GPL-3.0, jo32/tvbox-silicon;
// this plugin is AGPL-3.0), not a redraw: the same Group, the
// same overlay order, the same numbers. 1.0.9–1.0.25 each redrew
// the layout and Jack rejected all fifteen on device, so 1.0.26
// copies Yingxia's code and adapts only type names (Yingxia's
// store -> PlayerViewModel), unavailable APIs, and Jack's rule
// that glass/studio stay themselves sideways (Yingxia forces
// standard sideways except turntable; Jack explicitly rejects
// that for Aloha).
//
// Yingxia's structure, in order:
//   - `sideways` is `verticalSizeClass == .compact` from the
//     environment — no GeometryReader, no container frame, no
//     passed sizes, no safe-area ignore on the page. The page
//     is laid out by the presentation itself.
//   - Portrait: VStack(spacing: 0) { panel ? compact header +
//     panel : Spacer(12) + EMPTY square placeholder + Spacer(12)
//     + full header; controls }. Landscape: HStack(spacing: 28)
//     { placeholder | right column; panel ? left column +
//     panel }.
//   - The cover is an EMPTY `Color.clear.aspectRatio(1, .fit)`
//     placeholder holding the matched-geometry source; the
//     artwork is drawn ONCE in a Group-level `.overlay`, before
//     padding, with `matchedGeometryEffect(isSource: false)`.
//     No image ever lives inside a box: 1.0.25 put the
//     AsyncImage inside the square box and the loaded image's
//     intrinsic 16:9 drove the layout on device
//     (place 490x274 / 530x297 / 832x465 / 774x433).
//   - Padding: horizontal 28, top 56 sideways-or-panel / 30,
//     bottom 6. Close chevron + grabber in a top overlay (16
//     horizontal, 8 top; grabber itself +8 top). Background:
//     blurred cover + average-colour gradient (black 0.2 top
//     -> 0.62 bottom), ignoresSafeArea. Forced dark, white
//     foreground/tint. `.presentationDragIndicator(.visible)`.
//     (Yingxia's `.presentationBackground` is sheet-only and
//     dead in our fullScreenCover; the gradient is already the
//     page background.)
//   - Controls in Yingxia's order/paddings: scrubber top 16,
//     status row (26pt fixed, top 2), transport (84pt, 72pt
//     control frames), volume top 4, bottom bar 50pt.
//   - The opening is Yingxia's `MusicNowPlayingOpening` +
//     `PresentationLanded`: the player is built only once the
//     presented screen has come to rest (transition
//     coordinator / display link following the window layer to
//     within 1.5pt of full size / viewDidAppear / 1s fallback),
//     never after a fixed sleep. 1.0.25 built after a fixed
//     0.25s sleep — mid-transition, at a half-way size.
//   - The 1.0.23 diagnostic readout (yellow DBG numbers
//     on black, fed by background GeometryReaders) was
//     removed in 1.0.40 (Jack 2026-12-08 15:58 HST: it was
//     for testing and never left): Yingxia has no such
//     readout, and the layout was proven on device.
//   - Skins (glass / studio / turntable) live in
//     MusicPlayerSkins.swift, ported the same way; this file
//     keeps the standard page plus the shared subviews the
//     skins reuse (SeekBar, VolumeBar, AirPlayButton,
//     UpNextPanelView).
//
// Known gaps vs Yingxia (not claimed): no crossfade in the
// artwork (AsyncImage, no MusicLargeArtwork fades); no
// audio-level tap for the studio wave (an HLS stream reads
// nothing through Yingxia's tap either, so the wave's
// middling motion matches). The zoom from the mini player,
// the lyrics' timing bar and the wait screen's BreathingField
// dots landed in 1.0.101.
// PlayerViewModel stays the single source of truth; this view
// only reads and sends commands.

import SwiftUI
import UIKit
import AVFoundation
import AVKit
import MediaPlayer

struct NowPlayingView: View {
    let player: PlayerViewModel
    /// The home view model (1.0.114), for the menu's Add to
    /// Playlist submenu and the album-on-screen check. A plain
    /// `let`: this page must not re-run when the home model
    /// publishes — the menu observes it itself.
    let viewModel: AlohaViewModel

    /// Which panel replaces the cover position (none = cover).
    private enum Panel {
        case none
        case lyrics
        case upNext
    }

    @State private var panel: Panel = .none
    /// Whether the lyrics' timing bar is up over the panel (Yingxia `showsTiming`, `MusicNowPlayingScreen.swift:28`).
    @State private var showsTiming = false
    /// The cover shrunk to 48px for the standard backdrop's two turning layers (Yingxia `MusicArtworkBackdrop.thumbnail`).
    @State private var backdropThumbnail: (url: URL, image: CGImage)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Which sheet the "..." menu opened (song info, lyrics editor, lyrics timing, channels): owned
    /// here, not by the menu — Yingxia owns the same states on its screen (`showsChannels` /
    /// `showsSongInfo` / `showsLyricsPicker` / `showsTiming`, `MusicNowPlayingScreen.swift:19-26`).
    /// A presented sheet stays put across parent re-renders: sheet presentation is driven by this
    /// item's presence, not by body evaluation, so the 0.5s playback ticks cannot disturb it.
    @State private var menuSheet: MoreMenuSheet?
    @StateObject private var averageColor = CoverAverageColor()
    /// Yingxia's matched-geometry namespace for the cover:
    /// the empty placeholder (and the 64pt compact slot)
    /// are the source, the page-level artwork overlay is
    /// `isSource: false`.
    @Namespace private var cover
    /// Yingxia's `sideways`, verbatim: the environment
    /// vertical size class. 1.0.21/1.0.22 read it from a
    /// GeometryReader / live traits instead, on the theory
    /// the environment class goes stale on Duo after
    /// unfolding — but the container-geometry sideways was
    /// itself a deviation, and 1.0.25 (which used it, plus a
    /// root GeometryReader, explicit frames and passed sizes)
    /// still failed on device in every morphology. 1.0.26
    /// copies Yingxia: the environment class, nothing else.
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var sideways: Bool { verticalSizeClass == .compact }

    /// The page is always presented full-screen here, so
    /// Yingxia's `coversScreen` is true.
    private var coversScreen: Bool { true }

    /// The 1.0.23 diagnostic readout and its feeding
    /// GeometryReaders were removed in 1.0.40 (Jack
    /// 2026-12-08 15:58 HST: testing-only numbers, never
    /// to ship): Yingxia has no such readout. The state
    /// and the background readers fed only the readout
    /// and never fed layout, so removing them changes
    /// nothing about the layout.

    var body: some View {
        // 1.0.26: Yingxia's page has NO root GeometryReader,
        // no explicit container frame and no safe-area ignore
        // — the page is laid out by the presentation itself
        // (host-root fullScreenCover, see AlohaModule).
        // The 1.0.25 root GeometryReader + containerSize state
        // + explicit frames + passed sizes were a deviation
        // that did not control the layout on device.
        // 1.0.40 removed the last background GeometryReader
        // with the DBG readout: it fed only the readout.
        // The four sheets the "..." menu opens (song info,
        // lyrics editor, lyrics timing, channels) live on
        // this view as `menuSheet`, as on Yingxia's screen.
        content()
        .sheet(item: $menuSheet) { sheet in
            switch sheet {
            case .songInfo:
                SongInfoSheet(player: player)
            case .lyricsEditor:
                if let track = player.currentTrack, let store = player.lyricsStore {
                    LyricsEditorView(store: store, track: track)
                }
            case .lyricsPicker:
                if let track = player.currentTrack, let store = player.lyricsStore {
                    LyricsPickerView(store: store, track: track, accent: player.themeAccent)
                }
            case .lyricsAppearance:
                NavigationStack {
                    LyricsAppearanceView()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button(L.string("settings.done")) { menuSheet = nil }
                            }
                        }
                }
            case .channels:
                ChannelsSheet(player: player)
            case .sound:
                NavigationStack {
                    MusicSoundForm(accent: player.themeAccent, amber: player.themeAmber)
                        .navigationTitle(L.string("sound.title"))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button(L.string("settings.done")) { menuSheet = nil }
                            }
                        }
                }
            }
        }
        .preferredColorScheme(.dark)
        .foregroundStyle(.white)
        .interactiveDismissDisabled(player.presentedStyle == .turntable)
        .onAppear {
            averageColor.load(url: player.currentCoverURL)
        }
        .onChange(of: player.currentTrack?.videoId) { _ in
            averageColor.load(url: player.currentCoverURL)
        }
        .onChange(of: panel) { _, _ in showsTiming = false }
        .task(id: player.currentTrack?.videoId) {
            // The song's music video is looked up while the page
            // is up, so the menu's Play MV appears only once one
            // is found (Yingxia `MusicVideoLookup`,
            // `App/MusicVideoViews.swift:25-40`).
            await player.lookupMusicVideoForCurrentTrack()
        }
        .task(id: player.currentTrack?.videoId) {
            // While this song plays, the next song's cover is fetched so its backdrop is ready
            // (Yingxia `MusicNowPlayingScreen.swift:66-71`: the average colour, then the next track's artwork).
            guard let next = player.upNextTracks.first?.track, let url = next.coverURL,
                  url != player.currentCoverURL, !url.isFileURL else { return }
            _ = await CoverImageCache.shared.data(for: url)
        }
    }

    // MARK: - Skin dispatch

    @ViewBuilder
    private func content() -> some View {
        // 1.0.26: no forcing, no pinning. Yingxia forces the
        // standard layout sideways except turntable
        // (MusicNowPlayingScreen `shown`), but Jack wants the
        // chosen skin to stay itself in landscape — glass and
        // studio turning into standard on rotate is the bug he
        // reported (2026-12-08 01:53 / 01:55 HST). Each skin
        // lays out in both orientations, from its own
        // GeometryReader where Yingxia has one, and nothing is
        // passed down: the 1.0.25 pinning (root containerSize
        // + explicit frames + passed sizes) was a deviation
        // from Yingxia and did not control the layout.
        switch player.presentedStyle {
        case .standard:
            standardPage
        case .glass:
            // Yingxia passes the same `moreMenu` in with the skin's own label (17pt in 34pt).
            GlassSkinView(player: player, menu: moreMenu(labelStyle: .glass))
        case .studio:
            // Yingxia passes the same `moreMenu` in with the skin's own label (15pt in 36pt).
            StudioSkinView(player: player, menu: moreMenu(labelStyle: .studio))
        case .turntable:
            // Yingxia passes the same `moreMenu` in with the skin's own label (17pt in 40pt).
            TurntableSkinView(player: player, menu: moreMenu(labelStyle: .turntable))
        }
    }

    // MARK: - Standard page (Yingxia `standard`, 1.0.26)

    /// Yingxia's `standard(music)`, verbatim in structure
    /// and numbers: the portrait/landscape stack in a Group,
    /// the artwork drawn ONCE in a Group-level overlay BEFORE
    /// padding, fixed padding (horizontal 28, top 56
    /// sideways-or-panel / 30, bottom 6), white foreground
    /// and tint, the close chevron + grabber in a top overlay
    /// (only when coversScreen — always true here), the
    /// blurred-cover background ignoring the safe area,
    /// forced dark, `.presentationDragIndicator(.visible)`.
    /// Yingxia's `.presentationBackground` is sheet-only and
    /// dead in our fullScreenCover; the same gradient is
    /// already the page background (see `standardBackground`).
    private var standardPage: some View {
        Group {
            if sideways {
                landscapeContent
            } else {
                portraitContent
            }
        }
        .overlay { artworkOverlay }
        // The full-screen close button sits in the top overlay
        // (8pt + 40pt). A sideways cover, or the small cover
        // beside the title with a panel open, starts at the
        // very top of the content, so both must clear that row:
        // otherwise the button lands on the artwork (#4532).
        .padding(.horizontal, 28)
        .padding(.top, coversScreen && (sideways || panel != .none) ? 56 : 30)
        .padding(.bottom, 6)
        .foregroundStyle(.white)
        .tint(.white)
        .overlay(alignment: .top) {
            if coversScreen {
                HStack {
                    Button {
                        player.closeNowPlaying()
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(width: 40, height: 40)
                            .background(.white.opacity(0.14), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L.string("player.close"))
                    Spacer(minLength: 0)
                    grabber
                    Spacer(minLength: 0)
                    Color.clear.frame(width: 40, height: 40)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
        }
        .background { standardBackground.ignoresSafeArea() }
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(coversScreen ? .dark : nil)
        .presentationDragIndicator(.visible)
    }

    /// The centred grabber capsule in the top overlay row
    /// (Yingxia: white 0.35, 36x5, +8pt top of its own).
    private var grabber: some View {
        Capsule()
            .fill(.white.opacity(0.35))
            .frame(width: 36, height: 5)
            .padding(.top, 8)
            .accessibilityHidden(true)
    }

    // MARK: - Standard portrait

    /// Yingxia portrait: no panel — the EMPTY square cover
    /// placeholder between two spacers, then the full header,
    /// then the controls. Panel open — the compact header
    /// first, then the panel in the cover's place.
    private var portraitContent: some View {
        VStack(spacing: 0) {
            if panel != .none {
                header(compact: true)
                panelView
            } else {
                Spacer(minLength: 12)
                coverPlaceholder
                Spacer(minLength: 12)
                header(compact: false)
            }
            controls
        }
    }

    // MARK: - Standard landscape

    /// Yingxia landscape: two columns, 28pt apart. No panel —
    /// the EMPTY square cover placeholder on the left, title
    /// + controls on the right. Panel open — compact header +
    /// controls on the left, the panel on the right.
    private var landscapeContent: some View {
        HStack(spacing: 28) {
            if panel != .none {
                VStack(spacing: 0) {
                    header(compact: true)
                    Spacer(minLength: 0)
                    controls
                }
                .frame(maxWidth: .infinity)
                panelView
            } else {
                coverPlaceholder
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    header(compact: false)
                    controls
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: - Cover / panels

    /// The scrubber, the status row, the transport, the volume
    /// and the bottom bar, in Yingxia's order and paddings
    /// (scrubber top 16, volume top 4). The scrubber fill is
    /// white — 0.78 at rest, 1 while dragging (Yingxia
    /// `MusicScrubber`, `MusicPlayerViews.swift:877`; the 1.0.35
    /// theme-accent fill was wrong).
    private var controls: some View {
        Group {
            SeekBar(player: player)
                .padding(.top, 16)
            statusRow
            transportRow
            VolumeBar()
                .padding(.top, 4)
            bottomBar
        }
    }

    /// Lyrics or Up Next, in the cover's place: under the
    /// title upright, the right-hand column sideways.
    @ViewBuilder
    private var panelView: some View {
        Group {
            switch panel {
            case .none:
                EmptyView()
            case .lyrics:
                if let store = player.lyricsStore, player.currentTrack != nil {
                    LyricsPanelView(store: store, player: player, fontSize: 28)
                        // The timing over the lines only when asked for in the menu: a tap on the lines or a
                        // scroll puts it away (Yingxia `MusicNowPlayingScreen.panelView`).
                        .simultaneousGesture(TapGesture().onEnded { hideTiming() })
                        .onUserScroll { hideTiming() }
                        .overlay(alignment: .bottom) {
                            if showsTiming, store.lyrics?.synced == true {
                                LyricsTimingBar(store: store, isPresented: $showsTiming)
                                    .padding(.bottom, 4)
                                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .bottom)))
                            }
                        }
                } else {
                    noLyricsEmptyState
                }
            case .upNext:
                UpNextPanelView(player: player)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
    }

    /// Put the lyrics' timing away (Yingxia `MusicNowPlayingScreen.hideTiming`).
    private func hideTiming() {
        guard showsTiming else { return }
        withAnimation(.smooth) { showsTiming = false }
    }

    private var noLyricsEmptyState: some View {
        // Yingxia `MusicNowPlayingLyrics`
        // (`MusicNowPlayingPanels.swift:67`): no lyrics is an
        // `EmptyResults` filling the panel, not a bare line.
        emptyState(symbol: "quote.bubble", title: L.string("lyrics.none"), message: L.string("lyrics.noneMessage"),
                   settings: player.themeSettings)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Yingxia's cover slot: EMPTY. `Color.clear` with a 1:1
    /// aspect holds the matched-geometry source; the artwork
    /// is drawn by `artworkOverlay` over the whole page and
    /// lands here by matched geometry. Nothing in this slot
    /// has an image in it, so a loaded image's intrinsic
    /// size can never drive the layout — 1.0.25 put the
    /// AsyncImage inside the box and the 16:9 intrinsic size
    /// drove it on device (place 490x274 / 530x297 /
    /// 832x465 / 774x433). The background GeometryReader
    /// that used to report the slot's size for the DBG
    /// readout was removed with it in 1.0.40.
    private var coverPlaceholder: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .matchedGeometryEffect(id: "cover", in: cover)
    }

    /// Yingxia's `artwork(music)`: the cover, drawn once over
    /// the page at the place laid out for it — large above the
    /// title, or small beside it while a panel is open. Large
    /// = no panel: corner radius 12, shadow black 0.35 / r16 /
    /// y14; small: 8, 0.3 / r8 / y5. The large cover steps
    /// back to 0.84x while paused, on a spring (response 0.5,
    /// damping 0.72). It stays opaque and keeps its image
    /// while it moves between the two places. No crossfade:
    /// Yingxia's MusicLargeArtwork fades between lookups and
    /// we have no equivalent — AsyncImage swaps in place.
    /// 1.0.72: the artwork itself is Yingxia's square box
    /// (`MusicArtwork`, `App/MusicMiniPlayer.swift:6-37`): a
    /// clear 1:1 box with the image in its overlay, the clip
    /// on the box, matched geometry outside. Before, this was
    /// a bare AsyncImage proposed the whole page rect by the
    /// overlay, and matched geometry scaled it non-uniformly
    /// onto the square slot — a 16:9 YouTube thumbnail came
    /// out stretched past the frame. A square box maps
    /// square-to-square, and `scaledToFill` inside it crops
    /// the thumbnail to the square, as `PosterImage` does.
    private var artworkOverlay: some View {
        let large = panel == .none
        return Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                // (1.0.81) A cached song's own cover file first —
                // Yingxia `PosterLoader`
                // (`App/GlassKit.swift:1471`).
                if let coverURL = player.currentTrack?.coverURL {
                    SavedCoverImage(remote: coverURL, local: player.currentLocalCoverURL) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.clear
                    }
                } else {
                    Image(systemName: "music.note")
                        .font(.largeTitle)
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: large ? 12 : 8))
            .shadow(color: .black.opacity(large ? 0.35 : 0.3), radius: large ? 16 : 8, y: large ? 14 : 5)
            .scaleEffect(!large || player.isPlaying || player.isResolving ? 1 : 0.84)
            .animation(.spring(response: 0.5, dampingFraction: 0.72), value: player.isPlaying)
            .matchedGeometryEffect(id: "cover", in: cover, isSource: false)
            .allowsHitTesting(false)
    }

    // MARK: - Background

    /// The cover itself, blurred far past recognition, in two layers that turn slowly against each other while
    /// the song plays, over the cover's average colour, dimmed toward the controls so white text stays clear.
    /// A new song's cover fades in over the last. Still under Reduce Motion. (Yingxia `MusicArtworkBackdrop`,
    /// `App/MusicArtworkBackdrop.swift:8-48`.)
    private var standardBackground: some View {
        GeometryReader { proxy in
            let side = max(proxy.size.width, proxy.size.height) * 1.25
            ZStack {
                // The average-cover gradient (Aloha's stops: black mix 0.2 top → 0.62 bottom, as before).
                LinearGradient(
                    colors: [
                        averageColor.color.darkened(by: 0.2),
                        averageColor.color.darkened(by: 0.62),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                if let thumbnail = backdropThumbnail {
                    TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || !player.isPlaying)) { timeline in
                        let turn = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 80) / 80 * 360
                        ZStack {
                            backdropLayer(thumbnail.image, side: side)
                                .rotationEffect(.degrees(reduceMotion ? 0 : turn))
                                .offset(x: -side * 0.18, y: -side * 0.22)
                            backdropLayer(thumbnail.image, side: side * 0.85)
                                .rotationEffect(.degrees(180 - (reduceMotion ? 0 : turn * 1.3)))
                                .offset(x: side * 0.22, y: side * 0.24)
                                .opacity(0.85)
                        }
                    }
                    .id(thumbnail.url)
                    .transition(.opacity)
                }
                // Darker toward the foot, where the controls are, and a little overall so a light cover keeps white text clear.
                LinearGradient(stops: [.init(color: .black.opacity(0.12), location: 0), .init(color: .black.opacity(0.22), location: 0.45),
                                       .init(color: .black.opacity(0.5), location: 1)], startPoint: .top, endPoint: .bottom)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
            .animation(.easeInOut(duration: 0.9), value: backdropThumbnail?.url)
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .ignoresSafeArea()
        .task(id: player.currentCoverURL) {
            guard let url = player.currentCoverURL, backdropThumbnail?.url != url else { return }
            guard let data = await CoverImageCache.shared.data(for: url), !Task.isCancelled else { return }
            guard let image = UIImage(data: data)?.cgImage else { return }
            let small = await Task.detached(priority: .utility) { Self.shrinkCover(image) }.value
            guard !Task.isCancelled, let small else { return }
            backdropThumbnail = (url, small)
        }
    }

    private func backdropLayer(_ image: CGImage, side: CGFloat) -> some View {
        Image(decorative: image, scale: 1).resizable().interpolation(.medium)
            .saturation(1.35)
            .frame(width: side, height: side)
            .blur(radius: side * 0.06, opaque: false)
    }

    /// The cover drawn at 48 × 48 with Core Graphics, on the CPU: never a Metal context, which the system stops an app
    /// for using in the background, where the song can change (Yingxia `MusicArtworkBackdrop.shrink`).
    private static func shrinkCover(_ image: CGImage) -> CGImage? {
        let side = 48
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        return context.makeImage()
    }

    // MARK: - Title row

    /// Yingxia's `header`: title + artist on the left, heart
    /// + "..." menu on the right. Compact (a panel is open):
    /// the artwork in an explicit 64x64 frame holds the
    /// cover's small slot, title `.headline`,
    /// artist `.subheadline`, heart 22pt, menu glyph 20pt, and
    /// 14pt bottom padding. Full: title `.title3` bold,
    /// artist `.title3` secondary, heart 24pt, menu glyph 22pt.
    /// The "..." button is a 40pt circle (white 0.16) in both.
    /// 1.0.26: the small slot is an EMPTY 64x64 clear frame
    /// holding the matched-geometry source (Yingxia verbatim)
    /// — the artwork overlay lands here while a panel is open.
    private func header(compact: Bool) -> some View {
        HStack(spacing: 14) {
            if compact {
                Color.clear.frame(width: 64, height: 64)
                    .matchedGeometryEffect(id: "cover", in: cover)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(player.currentTrack?.title ?? "")
                    .font(compact ? .headline : .title3.weight(.bold))
                    .lineLimit(1)
                Text(player.currentTrack?.displayArtist ?? L.string("player.unknownArtist"))
                    .font(compact ? .subheadline : .title3)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                player.toggleLikeCurrentTrack()
            } label: {
                Image(systemName: player.isCurrentTrackLiked ? "heart.fill" : "heart")
                    .font(.system(size: compact ? 22 : 24))
                    // Yingxia `FavoriteHeartButton`
                    // (`FavoriteControls.swift:4-25`, used in the
                    // standard header at
                    // `MusicNowPlayingScreen.swift:286-288`): rose
                    // when liked, secondary when not — not the
                    // system's red / white this used to draw.
                    .foregroundStyle(player.isCurrentTrackLiked ? Color(red: 0.95, green: 0.38, blue: 0.42) : .secondary)
                    // (1.0.112) Yingxia's heart label carries a
                    // 44pt frame (`artworkBadge(false)`,
                    // `FavoriteControls.swift:44-46`, HEAD
                    // 903fe33); the bare glyph answered only on
                    // the heart itself — the "..." menu's defect.
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .disabled(player.currentTrack == nil)
            .accessibilityLabel(L.string(player.isCurrentTrackLiked ? "favorites.unlike" : "favorites.like"))
            // Yingxia's standard label: the 20/22pt glyph in
            // a 40pt white-0.16 circle, whole round button
            // tappable (explicit content shape). The 40pt
            // frame below sizes the menu in this header.
            moreMenu(labelStyle: .standard(compact: compact))
                .frame(width: 40, height: 40)
        }
        .padding(.bottom, compact ? 14 : 0)
    }

    /// Build the "..." menu for a skin: Yingxia's `moreMenu`
    /// (`MusicNowPlayingScreen.swift:292`), a plain SwiftUI
    /// `Menu` — see `NowPlayingMoreMenu` below for why the
    /// plain menu is correct here (1.0.45: the player is
    /// `@Observable` now, so this view's body does not
    /// re-run on playback ticks and the menu value is not
    /// re-created).
    private func moreMenu(labelStyle: NowPlayingMoreMenu.LabelStyle) -> NowPlayingMoreMenu {
        NowPlayingMoreMenu(player: player, viewModel: viewModel, labelStyle: labelStyle, menuSheet: $menuSheet) {
            // Yingxia's timing item (`MusicNowPlayingScreen.swift:315-318`): switch to the lyrics panel
            // and put the timing bar over it — not a sheet.
            withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { panel = .lyrics }
            withAnimation(.smooth) { showsTiming = true }
        }
    }


// MARK: - Status row

    /// Yingxia's `playbackStatus`: a fixed 26pt row (the
    /// repeat button's 44pt tap area overhangs it instead of
    /// pushing the transport down). Failure amber / "finding
    /// the best channel…" / a 20pt clear space when there is
    /// nothing to say; sleep timer badge; repeat on the right
    /// (Off = two hand-drawn right arrows, All / One = system
    /// symbols 15pt semibold, all white), tapping cycles
    /// Off → All → One. Hidden while Up Next is open — the
    /// queue has its own repeat button there.
    ///
    /// (1.0.45) Its own view struct, not a computed property
    /// on this view: the sleep timer counts
    /// `sleepTimerRemaining` down once a second while armed,
    /// and a computed property's reads are attributed to this
    /// view's body — the page would re-run every second and
    /// re-create the "..." menu. Yingxia isolates the same
    /// moving part as its own view (`SleepTimerBadge`,
    /// `MusicNowPlayingScreen.swift`), so the countdown
    /// re-renders only this row.
    private var statusRow: some View {
        NowPlayingStatusRow(player: player, showRepeat: panel != .upNext)
    }

    // MARK: - Transport row

    // MARK: - Transport row

    /// Yingxia's `transport`: 84pt, Spacers at both ends
    /// and between. Previous 30pt / play-pause 44pt / next
    /// 30pt, each in a 72pt frame (taps only near the glyph).
    /// On failure the middle becomes retry 36pt; while
    /// resolving and not yet playing it becomes a large
    /// spinner in a 72pt frame.
    private var transportRow: some View {
        HStack {
            Spacer()
            transportControl("backward.fill", size: 30, label: L.string("player.previous")) {
                player.previousTrack()
            }
            .disabled(player.currentTrack == nil)
            Spacer()
            Group {
                if player.errorKey != nil {
                    transportControl("arrow.clockwise", size: 36, label: L.string("player.retry")) {
                        player.retryCurrentTrack()
                    }
                } else if player.isResolving && !player.isPlaying {
                    ProgressView()
                        .controlSize(.large)
                        .tint(.white)
                        .frame(width: 72, height: 72)
                } else {
                    transportControl(player.isPlaying ? "pause.fill" : "play.fill", size: 44, label: L.string(player.isPlaying ? "player.pause" : "player.play")) {
                        player.togglePlayPause()
                    }
                    .playPauseSymbolTransition()
                }
            }
            .disabled(player.currentTrack == nil)
            Spacer()
            transportControl("forward.fill", size: 30, label: L.string("player.next")) {
                player.nextTrack()
            }
            // Yingxia disables Next when there is no next song
            // (`MusicPlaybackSession.swift:529`: `canAdvance` is
            // `nextIndex(repeat:) != nil`); our `hasNext` is the
            // same rule (`PlaybackQueue.swift`: a later track in
            // play order, or the first again under Repeat All).
            .disabled(player.queue?.hasNext != true)
            Spacer()
        }
        .frame(height: 84)
    }

    /// Yingxia's `control`: a 72pt frame for even spacing,
    /// but taps land only near the glyph — a full-frame hit
    /// area fired when viewers tapped well away from the
    /// button (#4064).
    private func transportControl(_ symbol: String, size: CGFloat, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size))
                .foregroundStyle(.white)
                .frame(width: 72, height: 72)
                .contentShape(Rectangle().inset(by: 14))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: - Bottom bar

    /// 50pt, three equal parts: lyrics / AirPlay / Up Next.
    /// Selected: white 0.9 circle + the average cover colour
    /// darkened by 0.4 (Yingxia's `toggle`); unselected:
    /// secondary. Glyph `.body` semibold in a 40pt frame.
    private var bottomBar: some View {
        HStack(spacing: 0) {
            bottomBarButton(
                systemName: "quote.bubble",
                isSelected: panel == .lyrics,
                label: L.string("lyrics.title")
            ) {
                if panel == .lyrics {
                    panel = .none
                } else {
                    panel = .lyrics
                }
            }
            AirPlayButton()
                .frame(width: 40, height: 40)
                .frame(maxWidth: .infinity)
                .accessibilityLabel(L.string("nowplaying.airPlay"))
            bottomBarButton(
                systemName: "list.bullet",
                isSelected: panel == .upNext,
                label: L.string("nowplaying.upNext")
            ) {
                if panel == .upNext {
                    panel = .none
                } else {
                    panel = .upNext
                }
            }
        }
        .frame(height: 50)
    }

    private func bottomBarButton(systemName: String, isSelected: Bool, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                if isSelected {
                    Circle()
                        .fill(.white.opacity(0.9))
                        .frame(width: 40, height: 40)
                }
                Image(systemName: systemName)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(isSelected ? averageColor.color.darkened(by: 0.4) : .secondary)
            }
            .frame(maxWidth: .infinity)
        }
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - Refusal toast

}

// MARK: - Now Playing opening (1.0.26)
//
// Yingxia's `MusicNowPlayingOpening` + `PresentationLanded`,
// ported verbatim where the platform allows: the player is
// built only once the presented screen has come to rest, so
// it is never laid out mid-transition at a half-way size.
// Until then the skin's own ground with a loading spinner —
// the user is never stuck on a blank screen. 1.0.25 built
// after a fixed 0.25s `Task.sleep`, i.e. mid-transition, at
// a half-way size — a concrete candidate for the stale/wrong
// frames on device. Two adaptations: `withAnimation
// (completion:)` is iOS 17+, so on iOS 16 the fade-out is
// timed by hand (0.25s); the wait screen uses a large
// ProgressView, not Yingxia's BreathingField dots (we have
// no dot field). No zoom transition from the mini player
// (iOS 26, no namespace wired here).
struct NowPlayingOpening: View {
    let player: PlayerViewModel
    let viewModel: AlohaViewModel
    /// The opening phase lives in a retained object, NOT in @State.
    /// The `landed` closure (stored on the display-link controller)
    /// and the fade Task both write the phase; if the view is
    /// dismantled while either is still alive, a @State write goes
    /// through dead SwiftUI graph storage (unowned load, SIGABRT —
    /// the 1.0.27 crash, and again in 1.0.28 despite the dismantle
    /// hook and the window guard, which only stop the link when
    /// the teardown actually delivers them). A write to this
    /// object is always safe: the closure retains the object, so
    /// it outlives the view, and with no observers left the
    /// @Published send is a no-op. Yingxia keeps `phase` in
    /// @State because in its app teardown always delivers
    /// viewWillDisappear; in the plugin/host environment it can
    /// bypass it, so the state ownership is the adaptation.
    @StateObject private var phaseStore = PhaseStore()
    @StateObject private var averageColor = CoverAverageColor()

    /// The dots alone, then the player fading in over them,
    /// then the player alone (the spinner and its clock gone).
    /// Internal (not private): `PhaseStore.phase` is an internal
    /// @Published property, and Swift requires its type to be at
    /// least as visible (Build #229 failed on this otherwise).
    enum Phase { case opening, fading, open }

    /// Retained phase holder for the opening gate (see above).
    /// The fade clock lives here too, for the same reason: the
    /// `landed` closure cancels and stores it, so it must not
    /// be @State either.
    final class PhaseStore: ObservableObject {
        @Published var phase = Phase.opening
        var fadeTask: Task<Void, Never>?
    }

    /// (Re)starts the 0.25s fade clock. A re-land while the
    /// phase is already `.fading`, or an appear after the clock
    /// was cancelled by `onDisappear`, must still reach `.open`:
    /// otherwise the wait view (black ground + spinner) stays
    /// in the stack under the player and its spinner shows
    /// through the turntable stage's clear middle (Jack's
    /// 2026-12-08 09:25 screenshot: player visible, spinner
    /// stuck in the middle).
    private func startFade() {
        phaseStore.fadeTask?.cancel()
        phaseStore.fadeTask = Task {
            try? await Task.sleep(for: .seconds(0.25))
            if phaseStore.phase == .fading { phaseStore.phase = .open }
        }
    }

    var body: some View {
        ZStack {
            if phaseStore.phase != .open {
                NowPlayingWait(player: player, tint: averageColor.color)
            }
            if phaseStore.phase != .opening {
                NowPlayingView(player: player, viewModel: viewModel)
                    .transition(.opacity)
            }
        }
        .background {
            PresentationLanded {
                guard phaseStore.phase != .open else { return }
                if phaseStore.phase == .opening {
                    withAnimation(.easeOut(duration: 0.25)) { phaseStore.phase = .fading }
                }
                startFade()
            }
        }
        .onAppear {
            if phaseStore.phase == .fading { startFade() }
        }
        .onDisappear { phaseStore.fadeTask?.cancel() }
        .onAppear {
            averageColor.load(url: player.currentCoverURL)
        }
        .onChange(of: player.currentTrack?.videoId) { _ in
            averageColor.load(url: player.currentCoverURL)
        }
    }
}

/// The loading spinner on the ground the style draws on:
/// the cover's colour for Standard, black for Glass and
/// Turntable, Studio's light grey (Yingxia's
/// `MusicNowPlayingWait`, ground per `shown`). Jack's rule
/// (a): glass and studio stay themselves sideways, so the
/// ground follows the skin, not the sideways-forced standard.
private struct NowPlayingWait: View {
    let player: PlayerViewModel
    let tint: Color

    private var light: Bool { player.presentedStyle == .studio }

    var body: some View {
        ZStack {
            ground.ignoresSafeArea()
            if LoadingStyle.isClassic {
                ProgressView()
                    .controlSize(.large)
                    .tint(light ? .black : .white)
            } else if light {
                // The dots are white; on Studio's light ground they are drawn dark.
                BreathingField(pattern: .current).colorInvert().opacity(0.6).ignoresSafeArea()
            } else {
                BreathingField(pattern: .current).ignoresSafeArea()
            }
        }
        .preferredColorScheme(light ? .light : .dark)
        .accessibilityElement()
        .accessibilityLabel(L.string("nowplaying.playingNow"))
    }

    @ViewBuilder private var ground: some View {
        switch player.presentedStyle {
        case .studio:
            Color(red: 0.925, green: 0.925, blue: 0.94)
        case .glass, .turntable:
            Color.black
        case .standard:
            LinearGradient(colors: [tint.darkened(by: 0.2), tint.darkened(by: 0.62)], startPoint: .top, endPoint: .bottom)
        }
    }
}

/// Calls `landed` once the screen it is in has come to rest.
/// The zoom out of the mini player takes about a second to
/// report itself finished. UIKit's end of the presentation
/// (the transition coordinator's completion, `viewDidAppear`),
/// a screen that came on with no animation, or a second's
/// wait cover the landing. Yingxia ALSO followed the animated
/// window layer with a display link (`follow()`), to land a
/// few frames early — but that link is GONE here, on purpose:
/// it walked the whole window layer tree calling
/// `presentation()` on layers being torn down (opening
/// animation, skin switch), and `presentation()` on such a
/// layer loads an unowned Swift object through AnimationKit
/// and aborts (signal 6, `swift_unownedRetainStrong` inside
/// `follow()`, same +384 offset on 1.0.27, 1.0.28 and 1.0.29,
/// last seen when Jack switched player style 2026-12-08
/// 09:34 HST). The backtrace never reaches the `landed`
/// closure, so the 1.0.29 PhaseStore fix addressed the wrong
/// write. Landing a fraction later (coordinator / didAppear /
/// 1s fallback) is the safe trade; the player is still only
/// built once the cover has landed.
/// (Yingxia `PresentationLanded`, GPL-3.0, adapted: no
/// display link, no layer-tree walk.)
private struct PresentationLanded: UIViewControllerRepresentable {
    let landed: @MainActor () -> Void

    func makeUIViewController(context: Context) -> Controller { Controller(landed: landed) }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.landed = landed }

    /// SwiftUI's teardown hook. Stops the fallback so a late
    /// `land()` cannot fire after the view is dismantled.
    /// (`viewWillDisappear` alone does not cover every
    /// dismantle path in the host.)
    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) { controller.stop() }

    final class Controller: UIViewController {
        var landed: @MainActor () -> Void
        private var fallback: Task<Void, Never>?

        init(landed: @escaping @MainActor () -> Void) {
            self.landed = landed
            super.init(nibName: nil, bundle: nil)
        }
        required init?(coder: NSCoder) { nil }

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            // UIKit finds the presentation's coordinator from this child.
            if let coordinator = transitionCoordinator {
                coordinator.animate(alongsideTransition: nil) { [weak self] context in
                    if !context.isCancelled { self?.land() }
                }
            }
            // No display link here on purpose (see the struct note):
            // following the animated window layer crashed in
            // `follow()` on teardown. The 1-second fallback below
            // is the backstop.
            fallback?.cancel()
            fallback = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self?.land()
            }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            land()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            stop()
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            stop()
        }

        deinit {
            stop()
        }

        private func land() {
            stop()
            // A late fallback/coordinator call must not write to a view
            // that is no longer on screen (see dismantle note above).
            guard view.window != nil else { return }
            landed()
        }

        /// Stops the fallback. Internal (not private) so
        /// `dismantleUIViewController` can call it.
        func stop() {
            fallback?.cancel()
        }
    }
}

// MARK: - Per-song quality menu (1.0.103)

/// The song's quality in Now Playing (Yingxia `MusicQualityChoice`,
/// `App/MusicSoundView.swift:441-464`, #4882): what plays now, read
/// from the audio, and the quality for this song or as the default
/// (Music Settings › Audio Quality).
enum MusicQualityChoice: CaseIterable, Identifiable {
    case lossless, high, standard
    var id: Self { self }
    var preference: MusicQualityPreference {
        switch self {
        case .lossless: .losslessOnly
        case .high: .high
        case .standard: .standard
        }
    }
    var title: String {
        switch self {
        case .lossless: L.string("play.quality.lossless")
        case .high: L.string("play.quality.high")
        case .standard: L.string("play.quality.standard")
        }
    }
    /// The tier a stream's format belongs to.
    static func of(_ format: MusicAudioFormat?) -> MusicQualityChoice? {
        guard let format, format.codec != .unknown else { return nil }
        if format.isLossless { return .lossless }
        guard let bitrate = format.bitrate else { return nil }
        return bitrate >= 250 ? .high : .standard
    }
}

/// "Audio Quality" in Now Playing's More menu (Yingxia
/// `MusicQualityMenu`, `App/MusicSoundView.swift:469-497`): "This
/// Song" with the three choices (a checkmark on what plays now),
/// then the "Default Quality" picker for future songs. The label
/// shows the format read from the audio, or "Quality to be
/// confirmed" while it is unknown; an hourglass while a switch is
/// in flight.
struct MusicQualityMenu: View {
    let player: PlayerViewModel

    var body: some View {
        let format = player.currentQualityFormat
        let current = MusicQualityChoice.of(format)
        Menu {
            Section(L.string("play.quality.thisSong")) {
                ForEach(MusicQualityChoice.allCases) { choice in
                    Button { player.playQuality(choice.preference) } label: {
                        if choice == current { Label(choice.title, systemImage: "checkmark") } else { Text(choice.title) }
                    }
                    .disabled(player.changingQuality)
                }
            }
            Picker(selection: Binding(
                get: { player.defaultAudioQuality },
                set: { player.defaultAudioQuality = $0 }
            )) {
                ForEach(AudioQualityPreference.allCases, id: \.self) { quality in
                    Text(defaultQualityLabel(quality)).tag(quality)
                }
            } label: {
                Text(L.string("play.quality.default"))
            }
            .pickerStyle(.menu)
        } label: {
            // A label and a second line, as Skip intro / outro: a menu shows the line under the title.
            Label(L.string("play.quality.title"), systemImage: player.changingQuality ? "hourglass" : "waveform")
            Text(format.map { $0.codec == .unknown ? L.string("play.quality.unconfirmed") : $0.label } ?? L.string("play.quality.unconfirmed"))
        }
        .accessibilityIdentifier("music.quality")
    }

    private func defaultQualityLabel(_ quality: AudioQualityPreference) -> String {
        switch quality {
        case .losslessFirst: return L.string("settings.audioQuality.losslessFirst")
        case .losslessOnly: return L.string("settings.audioQuality.losslessOnly")
        case .high: return L.string("settings.audioQuality.high")
        case .standard: return L.string("settings.audioQuality.standard")
        }
    }
}

// MARK: - Status row

/// Yingxia's `playbackStatus` (`MusicNowPlayingScreen.swift:360-382`):
/// a fixed 26pt row — failure in amber / "finding the best
/// channel…" while resolving / a 20pt clear space when there is
/// nothing to say; the sleep timer badge; repeat on the right
/// (hidden while Up Next is open — the queue has its own repeat
/// button there). Its own view struct, not a computed property
/// on `NowPlayingView`: the sleep timer counts
/// `sleepTimerRemaining` down once a second, and a computed
/// property's reads are attributed to the page's body — the page
/// would re-run every second and re-create the "..." menu.
/// Yingxia isolates the same moving part as its own view
/// (`SleepTimerBadge`, `SleepTimer.swift:173`), so the countdown
/// re-renders only this row.
struct NowPlayingStatusRow: View {
    let player: PlayerViewModel
    let showRepeat: Bool

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let errorKey = player.errorKey {
                    Text(L.string(errorKey)).foregroundStyle(player.themeAmber)
                } else if let notice = player.notice {
                    Text(notice).foregroundStyle(.secondary)
                } else if player.isResolving {
                    Text(L.string("nowplaying.resolving")).foregroundStyle(.secondary)
                } else {
                    Color.clear.frame(width: 20)
                }
            }
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .lineLimit(1)
            sleepBadge
            Spacer(minLength: 0)
            if showRepeat {
                repeatButton
            }
        }
        .animation(.smooth, value: player.sleepTimerRemaining != nil || player.sleepEndsWithItem)
        .animation(.smooth, value: showRepeat)
        // A fixed height: the repeat button's larger tap area
        // overhangs the row instead of pushing the transport
        // down, so the page doesn't move when the queue opens.
        .frame(maxWidth: .infinity, minHeight: 26, maxHeight: 26, alignment: .leading)
        .padding(.top, 2)
    }

    /// Yingxia's `SleepTimerBadge` (`SleepTimer.swift:173-196`):
    /// the time left, ticking, with the moon, shown while a
    /// timer runs; a tap opens the same choices. The countdown
    /// already ticks once a second (`sleepTimerRemaining`), so
    /// no `TimelineView` is needed — this row re-renders on the
    /// countdown, nothing else. "End of Song" mode shows its
    /// label instead of a countdown (no seconds to count).
    @ViewBuilder
    private var sleepBadge: some View {
        if player.sleepTimerRemaining != nil || player.sleepEndsWithItem {
            Menu {
                // Yingxia's badge opens the same Sleep Timer
                // submenu, then Turn Off (`SleepTimerBadge`,
                // `App/SleepTimer.swift:168-196`).
                SleepTimerMenu(player: player)
                Button(L.string("nowplaying.sleep.off"), systemImage: "xmark") { player.setSleepTimer(minutes: nil) }
            } label: {
                Label(sleepBadgeText, systemImage: "moon.zzz.fill")
                    .font(.caption.weight(.semibold)).monospacedDigit().lineLimit(1)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(.white.opacity(0.1), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L.string("nowplaying.menu.sleepTimer"))
            .transition(.opacity.combined(with: .scale(scale: 0.9)))
        }
    }

    private var sleepBadgeText: String {
        if let remaining = player.sleepTimerRemaining {
            return formatTime(Double(remaining))
        }
        return L.string("nowplaying.sleep.endOfSong")
    }

    /// Yingxia's `MusicRepeatButton` (`MusicNowPlayingScreen.swift:468-505`):
    /// Off = two hand-drawn right arrows, All / One = system
    /// symbols 15pt semibold, all white; tapping cycles
    /// Off → All → One. 44pt tap area, trailing.
    private var repeatButton: some View {
        Button { player.cycleRepeatMode() } label: {
            repeatSymbol
                .foregroundStyle(.white)
                .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L.string("nowplaying.menu.repeat"))
        .accessibilityValue(repeatLabel)
    }

    @ViewBuilder
    private var repeatSymbol: some View {
        switch player.queue?.repeatMode ?? .off {
        case .off:
            RepeatOffIcon()
        case .all:
            Image(systemName: "repeat")
                .font(.system(size: 15, weight: .semibold))
        case .one:
            Image(systemName: "repeat.1")
                .font(.system(size: 15, weight: .semibold))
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

// MARK: - Repeat Off icon

/// Two small hand-drawn right arrows (Yingxia's repeat-off
/// glyph, `MusicNowPlayingScreen.swift:468-505`): shafts
/// stroked, triangular heads filled, on a Canvas — 15pt.
struct RepeatOffIcon: View {
    private static let iconSize: CGFloat = 15

    var body: some View {
        let arrowScale = Self.iconSize / 12
        Canvas { context, size in
            let lineWidth = 1.34 * arrowScale
            let start = lineWidth / 2
            let tip = size.width
            let headBase = tip - 4 * arrowScale
            let headHalfHeight = 3 * arrowScale
            let cornerRadius = 0.65 * arrowScale
            var shafts = Path()
            var heads = Path()
            for centerY in [size.height / 4, size.height * 3 / 4] {
                let center = CGPoint(x: headBase, y: centerY)
                let top = CGPoint(x: headBase, y: centerY - headHalfHeight)
                let point = CGPoint(x: tip, y: centerY)
                let bottom = CGPoint(x: headBase, y: centerY + headHalfHeight)
                shafts.move(to: CGPoint(x: start, y: centerY))
                shafts.addLine(to: CGPoint(x: headBase + start, y: centerY))
                heads.move(to: center)
                heads.addArc(tangent1End: top, tangent2End: point, radius: cornerRadius)
                heads.addArc(tangent1End: point, tangent2End: bottom, radius: cornerRadius)
                heads.addArc(tangent1End: bottom, tangent2End: center, radius: cornerRadius)
                heads.closeSubpath()
            }
            context.stroke(shafts, with: .foreground, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            context.fill(heads, with: .foreground)
        }
        .frame(width: 13 * arrowScale, height: 12 * arrowScale)
    }
}

// MARK: - AirPlay

/// The system route picker (white 0.6 when idle).
struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.activeTintColor = .white
        picker.tintColor = UIColor.white.withAlphaComponent(0.6)
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

// MARK: - Volume

/// The device volume, after Yingxia's `MusicVolumeSlider`
/// (GPL-3.0), verbatim in mechanism: the system's own slider
/// lives in a hidden MPVolumeView and carries the changes, as
/// players do, and while it is on screen the system's volume
/// overlay stays away. 1.0.26's `VolumeBridge` wrapped the
/// MPVolumeView in a host UIView and looked its slider up in
/// `layoutSubviews`; that wrapper is gone — the representable
/// returns the MPVolumeView itself, and the slider is taken in
/// `makeUIView` (and again in `updateUIView` if it was nil).
/// The studio skin mounts this on every switch to the style,
/// so the mechanism is Yingxia's proven one, not a local
/// reconstruction.
enum MusicVolumeSlider {
    /// The system slider inside the hidden volume view, once it exists.
    @MainActor final class SystemSlider {
        weak var slider: UISlider?
        func set(_ value: Double) {
            guard let slider else { return }
            slider.setValue(Float(min(1, max(0, value))), animated: false)
            slider.sendActions(for: .valueChanged)
        }
    }

    /// A 1x1 MPVolumeView, hidden: its internal slider is what
    /// really changes the system volume.
    struct HiddenVolumeView: UIViewRepresentable {
        let system: SystemSlider

        func makeUIView(context: Context) -> MPVolumeView {
            let view = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
            // Since iOS 26 the slider's knob is Liquid Glass, which shows through the near-zero opacity as a faint
            // capsule while the volume changes: in the middle of the player on every slide up or down. No knob, no capsule.
            view.setVolumeThumbImage(UIImage(), for: .normal)
            system.slider = view.subviews.compactMap { $0 as? UISlider }.first
            return view
        }

        func updateUIView(_ view: MPVolumeView, context: Context) {
            if system.slider == nil { system.slider = view.subviews.compactMap { $0 as? UISlider }.first }
        }
    }
}

/// Volume row, 40pt: speaker.fill + thin bar (7pt, 12pt while
/// dragging) + speaker.wave.3.fill. Dragging sets the volume
/// through the hidden MPVolumeView; tapping jumps to the point.
/// The plumbing is Yingxia's `MusicVolumeSlider`: a `@State`
/// level plus its `SystemSlider` (1.0.27; the old
/// `VolumeBridge` ObservableObject is gone).
struct VolumeBar: View {
    @State private var level = Double(AVAudioSession.sharedInstance().outputVolume)
    @State private var system = MusicVolumeSlider.SystemSlider()
    @State private var dragging: Double?

    /// `showIcons: false` for the glass skin: Yingxia's glass
    /// volume row draws the two speaker icons itself around
    /// the slider, so the bar must not draw its own (1.0.25
    /// doubled them).
    private let showIcons: Bool

    init(showIcons: Bool = true) {
        self.showIcons = showIcons
    }

    var body: some View {
        HStack(spacing: 12) {
            if showIcons {
                Image(systemName: "speaker.fill")
            }
            GeometryReader { proxy in
                let fraction = dragging ?? level
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22))
                    Rectangle().fill(.white.opacity(dragging == nil ? 0.78 : 1))
                        .frame(width: max(0, proxy.size.width * fraction))
                }
                .frame(height: dragging == nil ? 7 : 12)
                .clipShape(Capsule())
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let width = proxy.size.width
                        guard width > 0 else { return }
                        let fraction = min(1, max(0, Double(value.location.x / width)))
                        dragging = fraction
                        level = fraction
                        system.set(fraction)
                    }
                    .onEnded { _ in dragging = nil })
                .animation(.easeOut(duration: 0.15), value: dragging == nil)
            }
            .frame(height: 22)
            if showIcons {
                Image(systemName: "speaker.wave.3.fill")
            }
            MusicVolumeSlider.HiddenVolumeView(system: system)
                .frame(width: 1, height: 1)
                .opacity(0)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(height: 40)
        .onReceive(AVAudioSession.sharedInstance().publisher(for: \.outputVolume)) { volume in
            if dragging == nil { withAnimation(.easeOut(duration: 0.15)) { level = Double(volume) } }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L.string("player.volume"))
        .accessibilityValue("\(Int(level * 100))%")
        .accessibilityAdjustableAction { direction in
            level = min(1, max(0, level + (direction == .increment ? 0.0625 : -0.0625)))
            system.set(level)
        }
    }
}

// MARK: - Seek bar

/// Drag-from-origin seek bar, after Yingxia's MusicScrubber
/// (design studied, code written fresh): a drag moves from where
/// the song is by the finger's travel — a touch away from the
/// thumb does not jump there; only a tap goes to its point. The
/// fill is a rectangle clipped to the track's capsule, not a
/// capsule of its own: a capsule narrower than the bar's height
/// draws as a lens, so the fill's left end would come out
/// pointed. Elapsed on the left, -remaining on the right;
/// VoiceOver adjusts ±10 s.
struct SeekBar: View {
    let player: PlayerViewModel
    /// The fill: white — 0.78 at rest, 1 while dragging
    /// (Yingxia `MusicScrubber`, `MusicPlayerViews.swift:877`).
    /// The standard page used to pass the theme accent here
    /// (1.0.35); that was wrong, and every caller now takes
    /// the default.
    var fill: Color = .white
    @State private var dragging: Double?
    @State private var origin: (fraction: Double, x: CGFloat)?

    var body: some View {
        let total = max(player.duration, 0)
        let position = dragging.map { $0 * total } ?? min(player.currentTime, total)
        let fraction = total > 0 ? min(1, max(0, position / total)) : 0
        VStack(spacing: 4) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22))
                    Rectangle().fill(fill.opacity(dragging == nil ? 0.78 : 1))
                        .frame(width: max(0, proxy.size.width * fraction))
                }
                .frame(height: dragging == nil ? 7 : 12)
                .clipShape(Capsule())
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let width = proxy.size.width
                        guard total > 0, width > 0 else { return }
                        let start = origin ?? (fraction, value.startLocation.x)
                        origin = start
                        dragging = min(1, max(0, start.fraction + Double((value.location.x - start.x) / width)))
                    }
                    .onEnded { value in
                        defer { dragging = nil; origin = nil }
                        let width = proxy.size.width
                        guard total > 0, width > 0 else { return }
                        let tapped = hypot(value.translation.width, value.translation.height) < 6
                        let target = tapped ? min(1, max(0, Double(value.startLocation.x / width))) : dragging
                        if let target { player.seek(to: target * total) }
                    })
                .animation(.easeOut(duration: 0.15), value: dragging == nil)
            }
            .frame(height: 22)
            HStack {
                Text(formatTime(position))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Text(total > 0 ? "-" + formatTime(total - position) : "--:--")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .disabled(player.currentTrack == nil || total == 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L.string("player.scrubber"))
        .accessibilityValue(formatTime(position) + " / " + formatTime(total))
        .accessibilityAdjustableAction { direction in
            player.seek(to: min(max(0, player.currentTime + (direction == .increment ? 10 : -10)), total))
        }
    }
}

/// "0:00" / "61:01" for a number of seconds: Yingxia's
/// `MusicTime.text` (`MusicPlayerViews.swift:58-64`) — total
/// minutes, no hours branch; non-finite is "--:--". Shared by
/// the seek bar and the video player.
func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite else { return "--:--" }
    let total = Int(max(0, seconds).rounded(.down))
    return String(format: "%d:%02d", total / 60, total % 60)
}

// MARK: - Up Next panel

/// The queue ahead, in play order: title "待播清单" + remaining
/// count + shuffle / repeat capsule toggles; each row is a 44pt
/// cover + title / artist + duration. Long-press removes a track
/// from the queue. Empty state: "没有待播歌曲".
struct UpNextPanelView: View {
    let player: PlayerViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(L.string("nowplaying.upNext"))
                    .font(.headline)
                    .foregroundStyle(.white)
                // Yingxia shows the bare count (`MusicNowPlayingPanels.swift:96-110`):
                // a headline number in secondary, not a "N 首待播" caption.
                if !player.upNextTracks.isEmpty {
                    Text("\(player.upNextTracks.count)")
                        .font(.headline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Spacer()
                capsuleToggle(
                    symbol: "shuffle",
                    label: L.string("nowplaying.shuffle"),
                    isOn: player.queue?.isShuffling == true
                ) {
                    player.toggleShuffle()
                }
                .disabled((player.queue?.tracks.count ?? 0) < 2)
                capsuleToggle(
                    symbol: repeatIcon,
                    label: repeatLabel,
                    isOn: player.queue?.repeatMode != .off
                ) {
                    player.cycleRepeatMode()
                }
            }
            .padding(.top, 12)
            .padding(.bottom, 6)
            if player.upNextTracks.isEmpty {
                // Yingxia `MusicUpNext` (`MusicNowPlayingPanels.swift:86-88`):
                // no queue is an `EmptyResults` filling the panel.
                emptyState(symbol: "list.bullet", title: L.string("nowplaying.upNext.empty"),
                           message: L.string("nowplaying.upNext.emptyMessage"), settings: player.themeSettings)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(player.upNextTracks, id: \.index) { entry in
                            upNextRow(entry.track, index: entry.index)
                        }
                    }
                    .padding(.bottom, 12)
                }
            }
        }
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

    /// Yingxia's Up Next mode button (`MusicNowPlayingPanels.swift:112-124`):
    /// icon only, 15pt semibold, 46x30 capsule — black on white 0.9 when on,
    /// white on white 0.14 when off.
    private func capsuleToggle(symbol: String, label: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isOn ? Color.black : Color.white)
                .frame(width: 46, height: 30)
                .background(Capsule().fill(isOn ? Color.white.opacity(0.9) : Color.white.opacity(0.14)))
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func upNextRow(_ track: PlaylistTrack, index: Int) -> some View {
        Button {
            player.playTrack(at: index)
        } label: {
            HStack(spacing: 12) {
                // (1.0.81) A cached song's own cover file first —
                // Yingxia `PosterLoader`
                // (`App/GlassKit.swift:1471`).
                if let cover = track.coverURL {
                    SavedCoverImage(remote: cover, local: player.localCoverURL(for: track)) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.secondary.opacity(0.2)
                    }
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    Image(systemName: "music.note")
                        .frame(width: 44, height: 44)
                        .background(Color.secondary.opacity(0.2), in: RoundedRectangle(cornerRadius: 8))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if let artist = track.displayArtist {
                        Text(artist)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let duration = track.durationSeconds {
                    Text(formatTime(duration))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .padding(.vertical, 6)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(role: .destructive) {
                player.removeFromQueue(trackIndex: index)
            } label: {
                Label(L.string("nowplaying.upNext.remove"), systemImage: "trash")
            }
        }
    }
}

// MARK: - Song info sheet

/// The "歌曲信息" sheet from the "..." menu: title / artist /
/// album / duration / source / audio quality, read-only.
struct SongInfoSheet: View {
    let player: PlayerViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let track = player.currentTrack {
                    infoRow(L.string("nowplaying.info.title"), value: track.title)
                    if let artist = track.displayArtist {
                        infoRow(L.string("nowplaying.info.artist"), value: artist)
                    }
                    if let album = track.album {
                        infoRow(L.string("nowplaying.info.album"), value: album)
                    }
                    if let duration = track.durationSeconds {
                        infoRow(L.string("nowplaying.info.duration"), value: formatTime(duration))
                    }
                    infoRow(L.string("nowplaying.info.source"), value: sourceCredit)
                    if let quality = player.audioSourceLabel {
                        infoRow(L.string("nowplaying.info.quality"), value: quality)
                    }
                }
            }
            .navigationTitle(L.string("nowplaying.menu.songInfo"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L.string("lyrics.cancel")) { dismiss() }
                }
            }
        }
    }

    private func infoRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .multilineTextAlignment(.trailing)
        }
    }

    private var sourceCredit: String {
        guard let track = player.currentTrack else { return "YouTube" }
        switch track.effectiveSource {
        case .youtube, .spotify: return "YouTube"
        case .qq: return L.platformName(.qq)
        case .netease: return L.platformName(.netease)
        case .kuwo: return L.platformName(.kuwo)
        case .migu: return L.platformName(.migu)
        case .ext: return L.platformName(.ext)
        }
    }
}

// MARK: - Cover average colour

/// The cover's average colour (1x1 draw), for the standard
/// background gradient. Falls back to dark grey with no cover.
@MainActor
final class CoverAverageColor: ObservableObject {
    @Published var color: Color = Color(white: 0.12)
    private var task: Task<Void, Never>?

    func load(url: URL?) {
        task?.cancel()
        guard let url else {
            color = Color(white: 0.12)
            return
        }
        task = Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = UIImage(data: data),
                  let cgImage = image.cgImage else { return }
            let uiColor = CoverAverageColor.averageColor(of: cgImage)
            guard !Task.isCancelled else { return }
            color = Color(uiColor)
        }
    }

    private static func averageColor(of cgImage: CGImage) -> UIColor {
        let width = 1
        let height = 1
        let bytesPerPixel = 4
        let bytesPerRow = bytesPerPixel * width
        var pixel = [UInt8](repeating: 0, count: bytesPerPixel)
        guard let context = CGContext(
            data: &pixel,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return UIColor(white: 0.12, alpha: 1) }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return UIColor(
            red: CGFloat(pixel[0]) / 255,
            green: CGFloat(pixel[1]) / 255,
            blue: CGFloat(pixel[2]) / 255,
            alpha: 1
        )
    }
}

extension Color {
    /// Mix this colour toward black by `amount` (0 = unchanged,
    /// 1 = black): the standard background gradient.
    func darkened(by amount: CGFloat) -> Color {
        let uiColor = UIColor(self)
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        guard uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return self }
        let factor = 1 - min(1, max(0, amount))
        return Color(red: Double(red * factor), green: Double(green * factor), blue: Double(blue * factor))
    }
}

// MARK: - Bare video layer

/// A bare video layer (no transport controls) for the full-screen
/// video player. It renders the shared AVPlayer; the video player
/// view owns the chrome (Done, scrubber, play/pause).
///
/// The view's backing layer IS the AVPlayerLayer, so UIKit resizes
/// the video layer automatically on every bounds change (rotation,
/// Duo fold/unfold, container resize). 1.0.2 added the layer as a
/// plain sublayer and only set its frame in updateUIView, which
/// SwiftUI does not reliably call on resize — the layer kept a
/// stale (often zero) frame and the video was invisible even
/// though the item was playing.
struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerVideoView {
        let view = PlayerVideoView()
        view.backgroundColor = .black
        view.playerLayer.player = player
        // Letterbox: the video is usually 16:9 and the player view
        // is not — .resizeAspectFill would crop the sides off.
        view.playerLayer.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ uiView: PlayerVideoView, context: Context) {
        uiView.playerLayer.player = player
    }

    final class PlayerVideoView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}

// MARK: - The "..." menu (Yingxia `moreMenu`, one menu for every skin)

/// Which sheet the "..." menu opens, owned by `NowPlayingView` (not by the menu itself) —
/// Yingxia owns the same states on its screen (`showsChannels` / `showsSongInfo` /
/// `showsLyricsPicker` / `showsTiming`, `MusicNowPlayingScreen.swift:19-26`).
enum MoreMenuSheet: Identifiable {
    case songInfo
    case lyricsEditor
    case lyricsPicker
    case lyricsAppearance
    case channels
    case sound

    var id: Self { self }
}

/// The script submenu (Yingxia `MusicLyricsScriptPicker`, `App/MusicPlayerViews.swift:418-436`):
/// Automatic / Traditional / Simplified, shown when the lyric contains Chinese. Its own view so the
/// picker observes the lyrics store and the checkmark moves when the choice changes.
private struct LyricsScriptMenu: View {
    @ObservedObject var store: LyricsStore

    var body: some View {
        Menu {
            Picker(L.string("nowplaying.convertScript"), selection: $store.script) {
                ForEach(LyricsScript.allCases, id: \.self) { script in
                    Text(script.label).tag(script)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label(L.string("nowplaying.convertScript"), systemImage: "character")
        }
    }
}

/// Yingxia's `moreMenu(music)` (`MusicNowPlayingScreen.swift:292`): ONE menu for every skin — the
/// standard page uses it inline, and the glass, studio and turntable skins take it passed in
/// (1.0.34: the three skins used to carry their own short menus, so options were missing there).
/// Each skin keeps only its own "..." button look (Yingxia's sizes: standard 20/22pt in a 40pt
/// white-0.16 circle, glass 17pt in 34pt, studio 15pt in 36pt, turntable 17pt in 40pt).
///
/// WHY this plain SwiftUI `Menu` does not flicker here (1.0.45) — the structure Yingxia relies on,
/// ported instead of worked around:
///
/// Yingxia's session is `@Observable` (`MusicPlaybackSession.swift:14`), so only views that actually
/// read a property re-render when it changes. Its 0.25s tick sets only `position` / `duration`
/// (`MusicPlaybackSession.swift:1325-1337`); `isPlaying` is computed from `phase`. The screen's body
/// reads only the track, the style and the panel — never time — so the `Menu` value built in
/// `moreMenu(music)` is created once per track/style change, never on a tick, and the presented
/// `UIMenu` is never rebuilt while playing.
///
/// This plugin had the same plain `Menu` in 1.0.40/1.0.42 and it still flickered on device, because
/// the mechanism underneath was different in two places, both fixed in 1.0.45:
/// - The player was an `ObservableObject` with `@Published` time: every `@ObservedObject` view —
///   including `NowPlayingView`, whose body calls `moreMenu()` — re-ran twice a second, handing
///   SwiftUI a fresh menu value on every tick. The 1.0.42 `Equatable` gate could not save it: it
///   covered only the standard placement (`.equatable()` at the header call site); the three skin
///   placements passed a fresh `NowPlayingMoreMenu` on every tick, and a `.equatable()` wrapper
///   cannot be passed as the skins' `menu: NowPlayingMoreMenu` parameter anyway (different type).
///   The player is `@Observable` now (`PlayerViewModel`), so this view's body re-runs only when a
///   property it reads changes — and it reads none that move on a tick (see below).
/// - The 0.5s tick also assigned `isPlaying` on every tick, and this view reads `isPlaying` in its
///   own body (artwork scale, transport glyph). The tick no longer touches it (see
///   `PlayerViewModel`): `isPlaying` is set only on real transitions (pause / resume / play /
///   stop / track end), exactly as Yingxia's tick never touches `phase`.
/// - The sleep timer counts `sleepTimerRemaining` down once a second, and the status row read it
///   in this view's body — so an armed sleep timer would still re-run the page every second. The
///   status row is now its own view (`NowPlayingStatusRow` below), as Yingxia's sleep badge
///   (`SleepTimerBadge`) is its own view; the countdown re-renders only that row.
///
/// What this view's body reads, and why none of it moves on a tick: `player.currentTrack` (track
/// changes only), `player.presentedStyle` (style changes only), `panel` (`@State`), `isPlaying` /
/// `isResolving` / `errorKey` / `queue` (real transitions only), `themeAccent` / `themeAmber`
/// (theme picks only). `currentTime` / `duration` are read only by `SeekBar` and the studio
/// waveform — separate view structs, as Yingxia's `MusicScrubber` is its own view. The menu
/// content reads the track, the liked flag, the repeat mode, the style and the lyrics-store flags
/// — nothing time-varying — so an open menu is never rebuilt while playing. The player is held as
/// a plain `let` here, never `@ObservedObject`: with `@Observable`, reads in `body` track
/// without it.
struct NowPlayingMoreMenu: View {
    /// The player, for actions and menu content — deliberately NOT `@ObservedObject`: observing it
    /// would re-run this body on every publish. With `@Observable`, the content closure's reads
    /// track only the properties it actually reads (track, liked, repeat, style, lyrics flags),
    /// none of which move on a playback tick.
    let player: PlayerViewModel
    /// The home view model (1.0.114): the Add to Playlist
    /// submenu reads its playlists, and Go to Album checks
    /// whether that album's page is already on screen.
    /// Observed, so a playlist made or renamed elsewhere is
    /// in the submenu when it next opens.
    @ObservedObject var viewModel: AlohaViewModel
    let labelStyle: LabelStyle
    @Binding var menuSheet: MoreMenuSheet?
    /// Show the lyrics' timing bar over the lyrics panel (Yingxia's timing item): set by the parent, which
    /// owns the panel and the bar's state — a closure capturing @State writes works like a Button action.
    let onShowLyricsTiming: () -> Void

    /// The skin's own "..." button look (Yingxia's sizes).
    enum LabelStyle: Equatable {
        /// Standard: 20pt when a panel is open, 22pt otherwise, in a 40pt white-0.16 circle.
        case standard(compact: Bool)
        /// Glass: 17pt (the skin frames it 34pt).
        case glass
        /// Studio: 15pt (the skin frames it 36pt).
        case studio
        /// Turntable: 17pt (the skin frames it 40pt).
        case turntable
    }

    var body: some View {
        Menu {
            content
        } label: {
            label
        }
        .accessibilityLabel(L.string("player.more"))
    }

    /// The skin's own "..." button look (Yingxia's sizes).
    /// (1.0.112) Every label carries its own frame and content
    /// shape, as Yingxia's labels do (`MusicNowPlayingScreen.swift:40,47,54`,
    /// HEAD 903fe33, where the comment says it plainly: a menu
    /// answers only where its own label is, and the three dots
    /// alone are some 17 by 4 points, so most taps on the
    /// button did nothing). Aloha had the frame and content
    /// shape on the Menu from outside for glass / studio /
    /// turntable, which does not widen the menu's own tap
    /// area — Jack: the button needed many taps to answer.
    @ViewBuilder
    private var label: some View {
        switch labelStyle {
        case .standard(let compact):
            Image(systemName: "ellipsis")
                .font(.system(size: compact ? 20 : 22, weight: .bold))
                .frame(width: 40, height: 40)
                .background(.white.opacity(0.16), in: Circle())
                // Yingxia makes the whole round button
                // tappable with an explicit content shape.
                .contentShape(.rect)
        case .glass:
            Image(systemName: "ellipsis").font(.system(size: 17, weight: .bold))
                .frame(width: 34, height: 34).contentShape(.rect)
        case .studio:
            Image(systemName: "ellipsis").font(.system(size: 15, weight: .bold))
                .frame(width: 36, height: 36).contentShape(.rect)
        case .turntable:
            Image(systemName: "ellipsis").font(.system(size: 17, weight: .bold))
                .frame(width: 40, height: 40).contentShape(.rect)
        }
    }

    /// The "..." menu (Yingxia `MusicNowPlayingScreen.moreMenu`, `App/MusicNowPlayingScreen.swift:292-360`):
    /// like, song info, add to playlist, view artist / album, play MV, choose lyrics, lyrics editor,
    /// lyric timing (synced lyrics only — it switches to the lyrics panel and puts the timing bar over it),
    /// Chinese script submenu (Chinese lyrics only), lyrics settings, then — with or without a track —
    /// video or channels, quality (a channel stream only, 1.0.103), download, repeat, style, sleep, stop.
    /// "Choose Lyrics…" is the candidate picker (1.0.102); the hand-edit editor keeps its own entry
    /// (Aloha's own feature — Yingxia has no hand-edit editor). Sound (1.0.106) follows Quality.
    @ViewBuilder
    private var content: some View {
        if let track = player.currentTrack {
            Button {
                player.toggleLikeCurrentTrack()
            } label: {
                Label(
                    L.string(player.isCurrentTrackLiked ? "favorites.unlike" : "favorites.like"),
                    systemImage: player.isCurrentTrackLiked ? "heart.slash" : "heart")
            }
            Button {
                menuSheet = .songInfo
            } label: {
                Label(L.string("nowplaying.menu.songInfo"), systemImage: "info.circle")
            }
            // Add to Playlist is Yingxia's submenu (1.0.114),
            // not a sheet button: New Playlist… plus each
            // playlist, tapped to add (`MusicPlaylistMenu`,
            // `App/MusicPlaylistViews.swift:38-70`; the menu
            // item is `MusicNowPlayingScreen.swift:306`). The
            // sheet stays for the row menus that still use it.
            // New Playlist… closes the player first: the name
            // prompt is asked at the root, under this cover.
            MusicPlaylistMenu(tracks: [track], viewModel: viewModel, onCreate: { player.nowPlayingPresented = false })
            artistItems(track)
            if let viewAlbum = player.onViewAlbum, showsAlbumItem(track) {
                Button {
                    viewAlbum(track)
                } label: {
                    Label(L.string("nowplaying.menu.viewAlbum"), systemImage: "square.stack")
                }
            }
            // Play MV only once the lookup has found one
            // (1.0.114; Yingxia `if let video`,
            // `MusicNowPlayingScreen.swift:309`) — not shown
            // by source and disabled while resolving.
            if player.foundMusicVideoTrackId == track.videoId {
                Button {
                    player.openMusicVideo()
                } label: {
                    Label(L.string("nowplaying.playMV"), systemImage: "music.note.tv")
                }
            }
            if player.lyricsStore != nil {
                // (1.0.102) "Choose Lyrics…" is Yingxia's candidate
                // picker (`MusicLyricsPicker`,
                // `MusicNowPlayingScreen.swift:311-313`), not the
                // editor — the picker lives in `LyricsPickerView`.
                Button {
                    menuSheet = .lyricsPicker
                } label: {
                    Label(L.string("lyrics.choose"), systemImage: "text.magnifyingglass")
                }
                // The hand-edit editor keeps its own entry:
                // Yingxia has no hand-edit editor, so this row has
                // no Yingxia source — it is Aloha's own feature,
                // kept rather than removed.
                Button {
                    menuSheet = .lyricsEditor
                } label: {
                    Label(L.string("lyrics.editorTitle"), systemImage: "text.quote")
                }
                if player.lyricsStore?.hasSyncedLyrics == true {
                    Button {
                        onShowLyricsTiming()
                    } label: {
                        Label(L.string("nowplaying.lyricsTime"), systemImage: "timer")
                    }
                }
                if player.lyricsStore?.lyricsContainChinese == true, let store = player.lyricsStore {
                    LyricsScriptMenu(store: store)
                }
                // (1.0.102) "Lyrics Settings…" opens the
                // lyrics-appearance page (Yingxia
                // `MusicNowPlayingScreen.swift:330`).
                Button {
                    menuSheet = .lyricsAppearance
                } label: {
                    Label(L.string("lyrics.settings"), systemImage: "paintpalette")
                }
                .accessibilityIdentifier("music.lyricsLook.open")
            }
            // Yingxia's Divider sits here — after the track
            // actions, before the player controls
            // (`MusicNowPlayingScreen.swift:324`).
            Divider()
        }
        // Video or channels: a track with its own video opens it; anything else — including no track at all —
        // shows Channels (Yingxia `sourceStream == nil` → Channels; the sheet handles an empty attempt list).
        if showsVideoAction {
            Button {
                player.openVideoPlayer()
            } label: {
                Label(L.string("nowplaying.menu.openInVideoPlayer"), systemImage: "play.rectangle")
            }
            .disabled(player.isResolving)
        } else {
            Button {
                menuSheet = .channels
            } label: {
                Label(L.string("nowplaying.menu.channels"), systemImage: "antenna.radiowaves.left.and.right")
            }
        }
        // (1.0.103) Per-song quality, after Channels/Video and
        // before download (Yingxia
        // `MusicNowPlayingScreen.swift:341`: `if music.offersQuality
        // { MusicQualityMenu() }` then Sound, then download).
        if player.offersQuality {
            MusicQualityMenu(player: player)
        }
        // (1.0.106) Sound, after Quality and before download
        // (Yingxia `MusicSoundMenuButton`,
        // `App/MusicSoundView.swift:501-510`): shown for every
        // song, channel stream or not — the page itself says
        // when the playing stream can't be tapped (HLS).
        MusicSoundMenuButton { menuSheet = .sound }
        downloadItems
        // Yingxia's `MusicRepeatPicker`
        // (`MusicNowPlayingScreen.swift:468-478`): the label
        // carries the current mode's symbol (`repeat`, One's
        // `repeat.1` — `MusicRepeatMode.symbol`,
        // `Sources/TVCore/MusicQueue.swift:155`), each row its
        // own, `.pickerStyle(.menu)`.
        Picker(selection: Binding(
            get: { player.queue?.repeatMode ?? .off },
            set: { player.setRepeatMode($0) }
        )) {
            Label(L.string("nowplaying.repeat.off"), systemImage: "repeat").tag(RepeatMode.off)
            Label(L.string("nowplaying.repeat.all"), systemImage: "repeat").tag(RepeatMode.all)
            Label(L.string("nowplaying.repeat.one"), systemImage: "repeat.1").tag(RepeatMode.one)
        } label: {
            Label(L.string("nowplaying.menu.repeat"),
                  systemImage: player.queue?.repeatMode == .one ? "repeat.1" : "repeat")
        }
        .pickerStyle(.menu)
        // Yingxia's Player Style picker
        // (`MusicNowPlayingScreen.swift:357-363`): a
        // `paintpalette` label, `.pickerStyle(.menu)`. The
        // choices carry no lock here — the plugin has no Pro.
        Picker(selection: Binding(
            get: { player.presentedStyle },
            set: { player.setPlayerStyle($0) }
        )) {
            ForEach(PlayerStyle.allCases, id: \.self) { style in
                Text(playerStyleName(style)).tag(style)
            }
        } label: {
            Label(L.string("nowplaying.menu.playerStyle"), systemImage: "paintpalette")
        }
        .pickerStyle(.menu)
        SleepTimerMenu(player: player)
        Button(role: .destructive) {
            player.stop()
        } label: {
            Label(L.string("player.stop"), systemImage: "xmark")
        }
    }

    /// Download, or Remove once the song is saved or on its way (Yingxia `MusicDownloadMenuItems`,
    /// `App/MusicDownloadsView.swift:493-510`): the check is the saved record plus the queue, not
    /// `localFileURL` — the same state logic as the cached page's `MusicDownloadTrackMenu`. A local file
    /// is not a cache entry, so it has no item at all.
    @ViewBuilder
    private var downloadItems: some View {
        if let track = player.currentTrack {
            let isSaved = player.downloadsStore?.tracks.contains(where: { $0.id == track.videoId }) == true
            let pendingItem = player.downloadQueue?.item(id: track.videoId)
            let isLocalOwn = track.catalogIDs?[.local] != nil
                || player.downloadsStore?.tracks.first(where: { $0.id == track.videoId })?.candidate?.platform == .local
            if isSaved && pendingItem == nil {
                Button(role: .destructive) {
                    removeDownload(track)
                } label: {
                    Label(L.string("downloads.removeFromCache"), systemImage: "trash")
                }
            } else if isSaved || pendingItem != nil {
                Button(role: .destructive) {
                    removeDownload(track)
                } label: {
                    Label(L.string("downloads.cancelCaching"), systemImage: "trash")
                }
            } else if !isLocalOwn {
                Button {
                    Task { await player.download(track: track) }
                } label: {
                    Label(L.string("search.download"), systemImage: "arrow.down.circle")
                }
            }
        }
    }

    /// Cancel a download on its way and drop the saved record, if any (the cached page's `removeDownload`).
    private func removeDownload(_ track: PlaylistTrack) {
        player.downloadQueue?.remove([track.videoId])
        if let store = player.downloadsStore, let saved = store.tracks.first(where: { $0.id == track.videoId }) {
            try? store.delete(saved)
        }
    }

    private func playerStyleName(_ style: PlayerStyle) -> String {
        switch style {
        case .standard: return L.string("settings.playerStyle.standard")
        case .glass: return L.string("settings.playerStyle.glass")
        case .studio: return L.string("settings.playerStyle.studio")
        case .turntable: return L.string("settings.playerStyle.turntable")
        }
    }

    /// Go to Artist (1.0.114, Yingxia `MusicArtistMenu`,
    /// `App/MusicView.swift:722-748`): one item for a single
    /// artist, a submenu naming each when several sing it,
    /// and no item at all when the song names no artist. The
    /// names come from Aloha's existing splitter
    /// (`MusicMatching.artistNames`), deduplicated in order.
    @ViewBuilder
    private func artistItems(_ track: PlaylistTrack) -> some View {
        let artists = MusicMatching.artistNames(track).reduce(into: [String]()) { names, name in
            if !names.contains(name) { names.append(name) }
        }
        if let viewArtist = player.onViewArtist, let first = artists.first {
            if artists.count == 1 {
                Button {
                    viewArtist(first)
                } label: {
                    Label(L.string("nowplaying.menu.viewArtist"), systemImage: "music.mic")
                }
            } else {
                Menu {
                    ForEach(artists, id: \.self) { artist in
                        Button {
                            viewArtist(artist)
                        } label: {
                            Label(artist, systemImage: "music.mic")
                        }
                    }
                } label: {
                    Label(L.string("nowplaying.menu.viewArtist"), systemImage: "music.mic")
                }
            }
        }
    }

    /// Whether Go to Album shows (1.0.114, Yingxia
    /// `MusicAlbumMenu`, `App/MusicView.swift:750-763`): left
    /// out when there is no album to look for, and when that
    /// album's page is already the one on screen. Aloha's
    /// lookup predicate is the union `MusicAlbumLookup.find`
    /// itself uses — an album known from an ID the song
    /// carries (`known`, own-library albums included), or a
    /// named album a catalog search can find (not an own song:
    /// its album lives on its server or in its folder). The
    /// on-screen album is the root stack's pushed destination,
    /// compared normalized as Yingxia compares its
    /// `musicAlbumOnScreen`.
    private func showsAlbumItem(_ track: PlaylistTrack) -> Bool {
        let lookable = MusicAlbumLookup.known(track) != nil
            || (!track.isOwn && !(track.album ?? "").isEmpty)
        guard lookable else { return false }
        let onScreen = viewModel.albumDestination.flatMap { $0.kind == .album ? $0.title : nil }
        return onScreen.map(MusicMatching.normalize) != track.album.map(MusicMatching.normalize)
    }

    /// Whether the "Open in Video Player" action applies: YouTube / Spotify tracks already have their own
    /// video — the same rule as `PlayerViewModel.showsVideoAction` (PlayerViewModel.swift:949).
    private var showsVideoAction: Bool {
        guard let track = player.currentTrack else { return false }
        return track.effectiveSource == .youtube || track.effectiveSource == .spotify
    }
}

/// The Sleep Timer submenu (1.0.114, Yingxia `SleepTimerMenu`,
/// `App/SleepTimer.swift:128-160`): an inline picker — Off
/// first, then 15/30/45 minutes, 1 hour, 90 minutes, End of
/// Song — ticking the choice in force, under a label with the
/// moon (`moon.zzz.fill` while on) and, while on, the status
/// as its subtitle ("Until 1:45 AM", or End of Song). Shared
/// by the "..." menu and the status row's badge, as Yingxia
/// shares it. The status reads the fixed deadline, never the
/// ticking remaining seconds, so an open menu is not rebuilt
/// every second.
struct SleepTimerMenu: View {
    let player: PlayerViewModel

    var body: some View {
        Menu {
            Picker(L.string("nowplaying.menu.sleepTimer"), selection: selection) {
                Text(L.string("nowplaying.sleep.offChoice")).tag(Choice.off)
                ForEach([15, 30, 45, 60, 90], id: \.self) { minutes in
                    Text(sleepLabel(minutes)).tag(Choice.minutes(minutes))
                }
                Text(L.string("nowplaying.sleep.endOfSong")).tag(Choice.endOfItem)
            }
            .pickerStyle(.inline)
        } label: {
            Label {
                Text(L.string("nowplaying.menu.sleepTimer"))
                if isOn { Text(status) }
            } icon: {
                Image(systemName: isOn ? "moon.zzz.fill" : "moon.zzz")
            }
        }
        .accessibilityIdentifier("sleepTimer.menu")
    }

    private enum Choice: Hashable { case off, minutes(Int), endOfItem }

    /// Yingxia `SleepTimer.label(minutes:)` wording
    /// (`App/SleepTimer.swift:110-114`), through Aloha's keys.
    private func sleepLabel(_ minutes: Int) -> String {
        switch minutes {
        case 15: return L.string("nowplaying.sleep.15")
        case 30: return L.string("nowplaying.sleep.30")
        case 45: return L.string("nowplaying.sleep.45")
        case 60: return L.string("nowplaying.sleep.60")
        default: return L.string("nowplaying.sleep.90")
        }
    }

    private var isOn: Bool { player.sleepEndsWithItem || player.sleepTimerDeadline != nil }

    /// Yingxia `SleepTimer.status` (`App/SleepTimer.swift:102-108`).
    private var status: String {
        if player.sleepEndsWithItem { return L.string("nowplaying.sleep.endOfSong") }
        guard let deadline = player.sleepTimerDeadline else { return L.string("nowplaying.sleep.offChoice") }
        return String(format: L.string("nowplaying.sleep.until"),
                      deadline.formatted(date: .omitted, time: .shortened))
    }

    private var selection: Binding<Choice> {
        Binding {
            if player.sleepEndsWithItem { return .endOfItem }
            return player.sleepTimerMinutes.map(Choice.minutes) ?? .off
        } set: { choice in
            switch choice {
            case .off: player.setSleepTimer(minutes: nil)
            case .minutes(let minutes): player.setSleepTimer(minutes: minutes)
            case .endOfItem: player.setSleepTimerEndOfSong()
            }
        }
    }
}

private extension View {
    /// Runs `action` when a finger starts scrolling the scroll view in here, not when it follows the song. iOS 17
    /// can't tell, so there only a tap or the time puts the lyrics' timing away.
    /// (Yingxia `MusicNowPlayingScreen.onUserScroll`, `App/MusicNowPlayingScreen.swift:841`.)
    @ViewBuilder func onUserScroll(_ action: @escaping () -> Void) -> some View {
        if #available(iOS 18, *) {
            onScrollPhaseChange { _, phase in if phase == .interacting { action() } }
        } else {
            self
        }
    }
}

/// "Channels" (Yingxia `MusicChannelsView`,
/// `MusicPlayerViews.swift:468-528`): one row per candidate the
/// resolver knows for the current track — playable with its
/// format label, failed with its error, or not tried yet.
/// Tapping a playable row switches the track to that channel
/// (`music.choose(candidate)`); tapping a failed row retries
/// it. The rows come from the player's last resolution, so
/// they are stable while playing — this sheet is NOT fed by
/// the 0.5s time observer.
struct ChannelsSheet: View {
    let player: PlayerViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if player.channelAttempts.isEmpty {
                    Text(L.string("nowplaying.channels.empty"))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(player.channelAttempts.enumerated()), id: \.offset) { _, attempt in
                        // Yingxia `MusicChannelsView`
                        // (`MusicPlayerViews.swift:505-518, 531-549`):
                        // the row's leading icon names its state —
                        // the channel now playing gets the speaker
                        // in the theme accent, a failed one the
                        // warning triangle in amber, an untried one
                        // the dashed circle in secondary — and the
                        // checkmark beside the current row is the
                        // theme accent, not green. The current row
                        // is disabled: it is already playing.
                        // The resolver stops at the first success,
                        // so the succeeded row is the channel now
                        // playing.
                        let isCurrent: Bool = {
                            if case .succeeded = attempt.outcome { return true }
                            return false
                        }()
                        Button {
                            player.chooseChannel(provider: attempt.provider)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: channelStatusSymbol(attempt, isCurrent: isCurrent))
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(channelStatusTint(attempt, isCurrent: isCurrent))
                                    .frame(width: 26)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(player.channelDisplayName(for: attempt.provider))
                                    Text(channelStatusText(attempt))
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if isCurrent {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(player.themeAccent)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                        .disabled(isCurrent)
                    }
                }
            }
            .navigationTitle(L.string("nowplaying.menu.channels"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L.string("settings.done")) { dismiss() }
                }
            }
        }
    }

    /// Yingxia `MusicChannelsView.rows`
    /// (`MusicPlayerViews.swift:531-549`): the row's leading
    /// symbol — the speaker for the channel now playing, the
    /// warning triangle for a failed one, the dashed circle
    /// for one not tried yet.
    private func channelStatusSymbol(_ attempt: ResolveAttempt, isCurrent: Bool) -> String {
        if isCurrent { return "speaker.wave.2.fill" }
        switch attempt.outcome {
        case .failed: return "exclamationmark.triangle.fill"
        case .notTried: return "circle.dashed"
        case .succeeded: return "speaker.wave.2.fill"
        }
    }

    /// The symbol's tint, same source: the theme accent for
    /// the channel now playing, amber for a failed one,
    /// secondary for one not tried yet.
    private func channelStatusTint(_ attempt: ResolveAttempt, isCurrent: Bool) -> Color {
        if isCurrent { return player.themeAccent }
        switch attempt.outcome {
        case .failed: return player.themeAmber
        case .notTried: return .secondary
        case .succeeded: return player.themeAccent
        }
    }

    private func channelStatusText(_ attempt: ResolveAttempt) -> String {
        switch attempt.outcome {
        case .succeeded(let format):
            // `L.string` takes no format arguments, so the format
            // label is appended plainly.
            if let format, !format.isEmpty {
                return "\(L.string("nowplaying.channels.playable")) · \(format)"
            }
            return L.string("nowplaying.channels.playable")
        case .failed(let error):
            return error.localizedDescription
        case .notTried:
            return L.string("nowplaying.channels.notTried")
        }
    }
}
