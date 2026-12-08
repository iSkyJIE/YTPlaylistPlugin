// MARK: - Full-screen Now Playing (1.0.9 rewrite, Yingxia §3)
//
// Standard page after Yingxia `MusicNowPlayingScreen` (GPL-3.0 —
// structure studied and adapted; this plugin is AGPL-3.0):
//   - Full-screen presentation via `fullScreenCover` (no iOS 26
//     zoom transition — deployment target is iOS 16).
//   - Portrait, 28pt side margins, top to bottom: the cover
//     is a FLEXIBLE placeholder (never a computed fixed size —
//     it takes whatever height is left, so the page fits any
//     Duo height); title row (title .title3 bold + artist
//     .title3 grey, heart + "..." menu right); thin scrubber
//     (7pt, 12pt while dragging); fixed 26pt status row
//     (failure amber / "finding best channel" / sleep badge +
//     repeat button, Off = two hand-drawn right arrows); 84pt
//     transport row; 40pt volume row (hidden 1x1 MPVolumeView
//     really changes the system volume); 50pt bottom bar
//     (lyrics / AirPlay / Up Next, three equal parts). The
//     close chevron + grabber live in a top overlay, NOT in
//     the VStack; page padding is the fixed Yingxia numbers
//     (horizontal 28, top 56 sideways-or-panel / 30, bottom 6)
//     with NO safeAreaInsets — the 1.0.9 page computed a fixed
//     cover box and padded by safeAreaInsets, and clipped on
//     short Duo screens (1.0.10 fix, per Jack's device report).
//     Lyrics / Up Next panels replace the cover position; the
//     cover shrinks to the title row. Landscape
//     (`verticalSizeClass == .compact`) is two columns: cover
//     full height left, title + controls right, panels in the
//     right column.
//   - Background: blurred cover, slow breathing, average-cover
//     colour gradient (black mix 0.2 top → 0.62 bottom). The whole
//     page is forced dark with white foreground.
//   - Skins (glass / studio / turntable) live in
//     MusicPlayerSkins.swift; this file keeps the standard page
//     plus the shared subviews the skins reuse (SeekBar,
//     VolumeBar, AirPlayButton, UpNextPanelView).
//
// Sizing is relative — no fixed widths — so it fits all six
// iPhone Duo morphologies, except for one width the page owns:
// `LiveDisplaySizeReader` (1.0.15) reports the display
// actually showing the app, the content is narrowed to that
// live width, and the live-derived size classes are injected
// (see `body`). The container alone cannot be trusted on the
// Duo — it can be the other display's size. PlayerViewModel
// stays the single source of truth; this view only reads and
// sends commands.

import SwiftUI
import UIKit
import AVFoundation
import AVKit
import MediaPlayer

struct NowPlayingView: View {
    @ObservedObject var player: PlayerViewModel

    /// Which panel replaces the cover position (none = cover).
    private enum Panel {
        case none
        case lyrics
        case upNext
    }

    @State private var panel: Panel = .none
    @State private var showingLyricsEditor = false
    @State private var showingLyricsTiming = false
    @State private var showingSongInfo = false
    @State private var breathing = false
    @StateObject private var averageColor = CoverAverageColor()
    @Namespace private var coverNamespace
    /// Yingxia's `sideways` (1.0.10): `verticalSizeClass ==
    /// .compact` — but read from the LIVE display size, not the
    /// inherited size class (1.0.15). On the Duo the cover's
    /// inherited traits can be the other display's: UIKit keeps
    /// the old orientation/size when the phone folds or unfolds
    /// until it is asked to re-evaluate (Yingxia's RootView
    /// comment, #3094 — it calls `PlayerOrientation.refresh()`
    /// on the size-class change to regular/regular for exactly
    /// this). The inherited `.compact` put the landscape
    /// two-column page and the iPad popover menu on the outer
    /// screen, and the 1.0.14 presenter move did not fix it —
    /// the mount point was never the (only) cause.
    @Environment(\.horizontalSizeClass) private var inheritedHorizontal
    @Environment(\.verticalSizeClass) private var inheritedVertical

    /// The size of the display actually showing the app
    /// (1.0.15), from `LiveDisplaySizeReader`. `.zero` until
    /// the first reading arrives; until then the page falls
    /// back to its container and the inherited size classes
    /// (the first layout pass).
    @State private var liveSize: CGSize = .zero

    /// The Duo split: the outer display is 466pt wide, the
    /// inner 626pt (LCDuoGeometry). At or above 600 the page
    /// uses the regular-width rules; below it the compact
    /// rules — which is what makes the "..." menu render as a
    /// compact menu instead of an iPad popover on the outer
    /// screen. These are injected into the page's environment
    /// below, so every child (including the system `Menu`)
    /// sees the live classes, not the stale inherited ones.
    private var liveHorizontal: UserInterfaceSizeClass {
        guard liveSize.width > 0 else { return inheritedHorizontal ?? .compact }
        return liveSize.width >= 600 ? .regular : .compact
    }

    private var liveVertical: UserInterfaceSizeClass {
        guard liveSize.width > 0 else { return inheritedVertical ?? .regular }
        return liveSize.width > liveSize.height ? .compact : .regular
    }

    private var sideways: Bool { liveVertical == .compact }

    /// The width the page content may use: never wider than
    /// the display actually showing the app. The container
    /// (the cover's window) can be the other display's size —
    /// wider than the outer screen — which spread every row
    /// past the right edge. The background still fills the
    /// whole container; only the content is narrowed, and the
    /// ZStack centres it (a wider-than-screen container is
    /// centred on the screen, per the 1.0.13 device evidence:
    /// the pause button sat near the screen centre, i.e. the
    /// centre of the wider container).
    private func contentWidth(containerWidth: CGFloat) -> CGFloat {
        guard liveSize.width > 0 else { return containerWidth }
        return min(containerWidth, liveSize.width)
    }

    var body: some View {
        // 1.0.15: Yingxia's layout is pure flexible — no explicit
        // frame, no measured window size — and the 1.0.11/1.0.12
        // frames froze the page to a measured window size (the
        // reader's callbacks never fired for the new size after
        // a fold / rotate). The 1.0.13 deletion went too far
        // the other way: with no size of its own the page took
        // whatever the container offered, and on the Duo the
        // container can be the OTHER display's size (UIKit
        // keeps the old orientation/size until asked to
        // re-evaluate — Yingxia #3094), so every row spread
        // past the right edge and the "..." menu rendered as an
        // iPad popover. The fix is a size the page owns and
        // that cannot go stale: `LiveDisplaySizeReader` reports
        // the foreground-active scene's screen, re-read on
        // layout / trait change / scene activation, and asks
        // UIKit to re-evaluate the orientation when the size
        // changes. The content is narrowed to that live width
        // (centred; the background still fills the container)
        // and the live-derived size classes are injected, so
        // the menu renders compact on the outer screen. A
        // layout-measured size cannot go stale; a cached one
        // can — and a container-measured one is the wrong
        // display's.
        GeometryReader { geo in
            ZStack {
                standardBackground
                content()
                    .frame(width: contentWidth(containerWidth: geo.size.width), alignment: .top)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .preferredColorScheme(.dark)
        .foregroundStyle(.white)
        .environment(\.horizontalSizeClass, liveHorizontal)
        .environment(\.verticalSizeClass, liveVertical)
        .background(LiveDisplaySizeReader { size in liveSize = size })
        .interactiveDismissDisabled(player.presentedStyle == .turntable)
        .sheet(isPresented: $showingLyricsEditor) {
            if let track = player.currentTrack, let store = player.lyricsStore {
                LyricsEditorView(store: store, track: track)
            }
        }
        .sheet(isPresented: $showingLyricsTiming) {
            if let store = player.lyricsStore {
                LyricsTimeAdjustView(store: store)
            }
        }
        .sheet(isPresented: $showingSongInfo) {
            SongInfoSheet(player: player)
        }
        .onAppear {
            averageColor.load(url: player.currentTrack?.coverURL)
            withAnimation(.easeInOut(duration: 6).repeatForever(autoreverses: true)) {
                breathing = true
            }
        }
        .onChange(of: player.currentTrack?.videoId) { _ in
            averageColor.load(url: player.currentTrack?.coverURL)
        }
    }

    // MARK: - Skin dispatch

    @ViewBuilder
    private func content() -> some View {
        switch player.presentedStyle {
        case .standard:
            standardPage
        case .glass:
            GlassSkinView(player: player)
        case .studio:
            StudioSkinView(player: player)
        case .turntable:
            TurntableSkinView(player: player)
        }
    }

    // MARK: - Standard page (Yingxia `standard`, 1.0.10)

    /// Yingxia's exact structure: portrait / landscape stack,
    /// the artwork drawn once as an overlay on the whole stack
    /// (it follows the `cover` placeholder via matched
    /// geometry), fixed page padding (horizontal 28, top 56
    /// sideways-or-panel / 30, bottom 6 — NO safeAreaInsets),
    /// and the close chevron + grabber in a top overlay, never
    /// inside the VStack. The page is always presented
    /// full-screen here, so Yingxia's `coversScreen` is true.
    private var standardPage: some View {
        Group {
            if sideways {
                landscapeContent
            } else {
                portraitContent
            }
        }
        .overlay { artwork }
        .padding(.horizontal, 28)
        .padding(.top, sideways || panel != .none ? 56 : 30)
        .padding(.bottom, 6)
        .overlay(alignment: .top) {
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

    /// The centred grabber capsule in the top overlay row.
    private var grabber: some View {
        Capsule()
            .fill(.white.opacity(0.35))
            .frame(width: 36, height: 5)
    }

    // MARK: - Standard portrait

    /// Yingxia portrait: no panel — a flexible square cover
    /// placeholder (it takes whatever height is left, never a
    /// computed fixed size) between two spacers, then the full
    /// header, then the controls. Panel open — the compact
    /// header first, then the panel in the cover's place.
    private var portraitContent: some View {
        VStack(spacing: 0) {
            if panel != .none {
                header(compact: true)
                panelView
            } else {
                Spacer(minLength: 12)
                Color.clear.aspectRatio(1, contentMode: .fit)
                    .matchedGeometryEffect(id: "cover", in: coverNamespace)
                Spacer(minLength: 12)
                header(compact: false)
            }
            controls
        }
    }

    // MARK: - Standard landscape

    /// Yingxia landscape: two columns, 28pt apart. No panel —
    /// the flexible square cover placeholder on the left, title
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
                Color.clear.aspectRatio(1, contentMode: .fit)
                    .matchedGeometryEffect(id: "cover", in: coverNamespace)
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
    /// (scrubber top 16, volume top 4).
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

    private var noLyricsEmptyState: some View {
        Text(L.string("lyrics.none"))
            .font(.subheadline)
            .foregroundStyle(.white.opacity(0.6))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The cover poster, drawn once over the whole page stack
    /// (Yingxia's `artwork`): it follows the `cover`
    /// placeholder via matched geometry, so opening a panel
    /// animates it down to the 64pt slot beside the title.
    /// Large (no panel): corner radius 12, shadow black 0.35 /
    /// 16 / y 14, and it steps back to 0.84x while paused on a
    /// spring (response 0.5, damping 0.72). Small (panel open):
    /// radius 8, shadow 0.3 / 8 / y 5, no pause shrink.
    private var artwork: some View {
        let large = panel == .none
        return ZStack {
            if let cover = player.currentTrack?.coverURL {
                AsyncImage(url: cover) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.secondary.opacity(0.2)
                }
                .clipShape(RoundedRectangle(cornerRadius: large ? 12 : 8))
            } else {
                Image(systemName: "music.note")
                    .font(.largeTitle)
                    .foregroundStyle(.white.opacity(0.7))
                    .background(Color.secondary.opacity(0.2))
                    .clipShape(RoundedRectangle(cornerRadius: large ? 12 : 8))
            }
        }
        .shadow(color: .black.opacity(large ? 0.35 : 0.3), radius: large ? 16 : 8, y: large ? 14 : 5)
        .scaleEffect(!large || player.isPlaying || player.isResolving ? 1 : 0.84)
        .animation(.spring(response: 0.5, dampingFraction: 0.72), value: player.isPlaying)
        .matchedGeometryEffect(id: "cover", in: coverNamespace, isSource: false)
        .allowsHitTesting(false)
    }

    // MARK: - Background

    /// Blurred cover, slowly breathing, under an average-cover
    /// colour gradient (black mix 0.2 top → 0.62 bottom). Falls
    /// back to a dark neutral gradient with no cover.
    private var standardBackground: some View {
        ZStack {
            if let cover = player.currentTrack?.coverURL {
                AsyncImage(url: cover) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color(.systemGray6)
                }
                .blur(radius: 60)
                .scaleEffect(breathing ? 1.46 : 1.4)
            } else {
                Color(.systemGray6)
            }
            LinearGradient(
                colors: [
                    averageColor.color.darkened(by: 0.2),
                    averageColor.color.darkened(by: 0.62),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
    }

    // MARK: - Title row

    /// Yingxia's `header`: title + artist on the left, heart
    /// + "..." menu on the right. Compact (a panel is open):
    /// a 64x64 `Color.clear` matched-geometry placeholder
    /// holds the cover's small slot, title `.headline`,
    /// artist `.subheadline`, heart 22pt, menu glyph 20pt, and
    /// 14pt bottom padding. Full: title `.title3` bold,
    /// artist `.title3` secondary, heart 24pt, menu glyph 22pt.
    /// The "..." button is a 40pt circle (white 0.16) in both.
    private func header(compact: Bool) -> some View {
        HStack(spacing: 14) {
            if compact {
                Color.clear.frame(width: 64, height: 64)
                    .matchedGeometryEffect(id: "cover", in: coverNamespace)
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
                    .foregroundStyle(player.isCurrentTrackLiked ? .red : .white)
            }
            .disabled(player.currentTrack == nil)
            .accessibilityLabel(L.string(player.isCurrentTrackLiked ? "favorites.unlike" : "favorites.like"))
            Menu {
                moreMenuContent
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: compact ? 20 : 22, weight: .bold))
                    .frame(width: 40, height: 40)
                    .background(.white.opacity(0.16), in: Circle())
            }
            .accessibilityLabel(L.string("player.more"))
        }
        .padding(.bottom, compact ? 14 : 0)
    }

    /// The "..." menu: like, song info, add to playlist, view
    /// artist / album, play MV, choose lyrics, lyric timing
    /// (synced lyrics only), simplified/traditional (Chinese
    /// lyrics only), open in video player, download, repeat
    /// picker, style picker, sleep timer, stop (red).
    @ViewBuilder
    private var moreMenuContent: some View {
        if let track = player.currentTrack {
            Button {
                player.toggleLikeCurrentTrack()
            } label: {
                Label(
                    L.string(player.isCurrentTrackLiked ? "favorites.unlike" : "favorites.like"),
                    systemImage: player.isCurrentTrackLiked ? "heart.fill" : "heart")
            }
            Button {
                showingSongInfo = true
            } label: {
                Label(L.string("nowplaying.menu.songInfo"), systemImage: "info.circle")
            }
            if let addToPlaylist = player.onAddToPlaylist {
                Button {
                    addToPlaylist(track)
                } label: {
                    Label(L.string("nowplaying.menu.addToPlaylist"), systemImage: "plus")
                }
            }
            if let viewArtist = player.onViewArtist {
                Button {
                    viewArtist(track)
                } label: {
                    Label(L.string("nowplaying.menu.viewArtist"), systemImage: "person")
                }
            }
            if let viewAlbum = player.onViewAlbum {
                Button {
                    viewAlbum(track)
                } label: {
                    Label(L.string("nowplaying.menu.viewAlbum"), systemImage: "square.stack")
                }
            }
            if player.showsMVAction {
                Button {
                    player.openMusicVideo()
                } label: {
                    Label(L.string("nowplaying.playMV"), systemImage: "music.note.tv")
                }
                .disabled(player.isResolving)
            }
            if player.lyricsStore != nil {
                Button {
                    showingLyricsEditor = true
                } label: {
                    Label(L.string("nowplaying.chooseLyrics"), systemImage: "text.quote")
                }
                if player.lyricsStore?.hasSyncedLyrics == true {
                    Button {
                        showingLyricsTiming = true
                    } label: {
                        Label(L.string("nowplaying.lyricsTime"), systemImage: "timer")
                    }
                }
                if player.lyricsStore?.lyricsContainChinese == true {
                    Button {
                        player.lyricsStore?.useSimplifiedChinese.toggle()
                    } label: {
                        Label(L.string("nowplaying.convertScript"), systemImage: "character.book.closed")
                    }
                }
            }
            if player.showsVideoAction {
                Button {
                    player.openVideoPlayer()
                } label: {
                    Label(L.string("nowplaying.menu.openInVideoPlayer"), systemImage: "play.rectangle")
                }
                .disabled(player.isResolving)
            }
            Button {
                Task { await player.download(track: track) }
            } label: {
                Label(L.string("nowplaying.menu.download"), systemImage: "arrow.down.circle")
            }
            .disabled(player.isDownloading)
            Picker(L.string("nowplaying.menu.repeat"), selection: Binding(
                get: { player.queue?.repeatMode ?? .off },
                set: { player.setRepeatMode($0) }
            )) {
                Text(L.string("nowplaying.repeat.off")).tag(RepeatMode.off)
                Text(L.string("nowplaying.repeat.all")).tag(RepeatMode.all)
                Text(L.string("nowplaying.repeat.one")).tag(RepeatMode.one)
            }
            Picker(L.string("nowplaying.menu.playerStyle"), selection: Binding(
                get: { player.presentedStyle },
                set: { player.setPlayerStyle($0) }
            )) {
                ForEach(PlayerStyle.allCases, id: \.self) { style in
                    Text(playerStyleName(style)).tag(style)
                }
            }
            Menu(L.string("nowplaying.menu.sleepTimer")) {
                Button(L.string("nowplaying.sleep.15")) { player.setSleepTimer(minutes: 15) }
                Button(L.string("nowplaying.sleep.30")) { player.setSleepTimer(minutes: 30) }
                Button(L.string("nowplaying.sleep.60")) { player.setSleepTimer(minutes: 60) }
                Button(L.string("nowplaying.sleep.off")) { player.setSleepTimer(minutes: nil) }
            }
            Button(role: .destructive) {
                player.stop()
            } label: {
                Label(L.string("player.stop"), systemImage: "xmark")
            }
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

    // MARK: - Status row

    /// Fixed 26pt: failure text (amber) / "finding the best
    /// channel…" / sleep timer badge; repeat button on the right
    /// (Off = two hand-drawn right arrows, All / One = system
    /// symbols), tapping cycles Off → All → One.
    private var statusRow: some View {
        HStack {
            statusText
            Spacer()
            Button {
                player.cycleRepeatMode()
            } label: {
                repeatButtonLabel
            }
            .accessibilityLabel(L.string("nowplaying.menu.repeat"))
        }
        .frame(height: 26)
    }

    @ViewBuilder
    private var statusText: some View {
        if let errorKey = player.errorKey {
            Text(L.string(errorKey))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.orange)
                .lineLimit(1)
        } else if player.isResolving {
            Text(L.string("nowplaying.resolving"))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
        } else if let remaining = player.sleepTimerRemaining {
            Label(formatSleep(remaining), systemImage: "moon.zzz.fill")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(.white.opacity(0.16), in: Capsule())
                .monospacedDigit()
        } else {
            Text("")
        }
    }

    @ViewBuilder
    private var repeatButtonLabel: some View {
        switch player.queue?.repeatMode ?? .off {
        case .off:
            RepeatOffIcon()
                .foregroundStyle(.white.opacity(0.7))
        case .all:
            Image(systemName: "repeat")
                .foregroundStyle(Color.accentColor)
        case .one:
            Image(systemName: "repeat.1")
                .foregroundStyle(Color.accentColor)
        }
    }

    private func formatSleep(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    // MARK: - Transport row

    /// 84pt: previous 30pt / play-pause 44pt in a 72pt frame /
    /// next 30pt. On failure the middle becomes retry; while
    /// resolving it becomes a large spinner.
    private var transportRow: some View {
        HStack {
            Button {
                player.previousTrack()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.white)
            }
            .disabled(player.currentTrack == nil)
            Spacer()
            Button {
                if player.errorKey != nil {
                    player.retryCurrentTrack()
                } else {
                    player.togglePlayPause()
                }
            } label: {
                if player.errorKey != nil {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 40))
                        .foregroundStyle(.white)
                } else if player.isResolving {
                    ProgressView()
                        .scaleEffect(1.6)
                        .tint(.white)
                } else {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: 72, height: 72)
            .disabled(player.currentTrack == nil)
            Spacer()
            Button {
                player.nextTrack()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.white)
            }
            .disabled(player.currentTrack == nil)
        }
        .frame(height: 84)
    }

    // MARK: - Bottom bar

    /// 50pt, three equal parts: lyrics / AirPlay / Up Next.
    /// Selected: white 0.9 circle + coloured icon.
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
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : .white.opacity(0.6))
            }
            .frame(maxWidth: .infinity)
        }
        .accessibilityLabel(label)
    }

    // MARK: - Refusal toast

}

// MARK: - Now Playing opening (1.0.14)
//
// The full-screen player while it opens, after Yingxia's
// `MusicNowPlayingOpening`: the page is built only once the
// cover has landed, so it is never laid out mid-transition at
// a half-way size. Until then the dark ground, a close button
// and the loading dots — the user is never stuck on a blank
// screen. The 0.25s matches the fade Yingxia uses.
struct NowPlayingOpening: View {
    @ObservedObject var player: PlayerViewModel
    @State private var landed = false

    var body: some View {
        ZStack {
            if landed {
                NowPlayingView(player: player)
                    .transition(.opacity)
            } else {
                Color.black.ignoresSafeArea()
                VStack {
                    HStack {
                        Button { player.closeNowPlaying() } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 16, weight: .semibold))
                                .frame(width: 40, height: 40)
                                .background(.white.opacity(0.14), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.white)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    Spacer()
                    ProgressView()
                        .tint(.white)
                    Spacer()
                }
            }
        }
        .animation(.easeOut(duration: 0.25), value: landed)
        .onAppear {
            Task {
                try? await Task.sleep(for: .seconds(0.25))
                landed = true
            }
        }
    }
}

// MARK: - Repeat Off icon

/// Two small hand-drawn right arrows (Yingxia's repeat-off
/// glyph): two ">" strokes drawn with paths, not a system
/// symbol.
struct RepeatOffIcon: View {
    var body: some View {
        HStack(spacing: 2) {
            chevron
            chevron
        }
    }

    private var chevron: some View {
        Path { path in
            path.move(to: CGPoint(x: 1, y: 1))
            path.addLine(to: CGPoint(x: 6, y: 6))
            path.addLine(to: CGPoint(x: 1, y: 11))
        }
        .stroke(.white.opacity(0.7), lineWidth: 2)
        .frame(width: 7, height: 12)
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

/// Bridge to the hidden MPVolumeView's slider: the visible
/// custom bar drives the real system volume through it.
final class VolumeBridge: ObservableObject {
    weak var systemSlider: UISlider?
    @Published var volume: Float = AVAudioSession.sharedInstance().outputVolume

    func setVolume(_ value: Float) {
        volume = min(1, max(0, value))
        guard let slider = systemSlider else { return }
        slider.setValue(volume, animated: false)
        slider.sendActions(for: .valueChanged)
    }
}

/// A 1x1 MPVolumeView, hidden: its internal slider is what
/// really changes the system volume.
struct HiddenVolumeView: UIViewRepresentable {
    let bridge: VolumeBridge

    func makeUIView(context: Context) -> VolumeHostView {
        VolumeHostView(bridge: bridge)
    }

    func updateUIView(_ uiView: VolumeHostView, context: Context) {}

    final class VolumeHostView: UIView {
        let bridge: VolumeBridge
        private let volumeView = MPVolumeView()

        init(bridge: VolumeBridge) {
            self.bridge = bridge
            super.init(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
            volumeView.showsRouteButton = false
            volumeView.frame = bounds
            addSubview(volumeView)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layoutSubviews() {
            super.layoutSubviews()
            if bridge.systemSlider == nil {
                bridge.systemSlider = volumeView.subviews.compactMap { $0 as? UISlider }.first
            }
        }
    }
}

/// Volume row, 40pt: speaker.fill + thin bar (7pt, 12pt while
/// dragging) + speaker.wave.3.fill. Dragging sets the volume
/// through the hidden MPVolumeView; tapping jumps to the point.
struct VolumeBar: View {
    @StateObject private var bridge = VolumeBridge()
    @State private var dragging: Double?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
                .foregroundStyle(.white.opacity(0.8))
            GeometryReader { proxy in
                let fraction = dragging ?? Double(bridge.volume)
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
                        bridge.setVolume(Float(fraction))
                    }
                    .onEnded { _ in dragging = nil })
                .animation(.easeOut(duration: 0.15), value: dragging == nil)
            }
            .frame(height: 22)
            Image(systemName: "speaker.wave.3.fill")
                .foregroundStyle(.white.opacity(0.8))
            HiddenVolumeView(bridge: bridge)
                .frame(width: 1, height: 1)
                .opacity(0)
        }
        .frame(height: 40)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L.string("player.volume"))
        .accessibilityValue("\(Int(bridge.volume * 100))%")
        .accessibilityAdjustableAction { direction in
            bridge.setVolume(bridge.volume + (direction == .increment ? 0.1 : -0.1))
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
    @ObservedObject var player: PlayerViewModel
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
                    .foregroundStyle(.white.opacity(0.7))
                    .monospacedDigit()
                Spacer()
                Text(total > 0 ? "-" + formatTime(total - position) : "--:--")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.7))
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

/// "0:00" / "1:02:03" for a number of seconds. Shared by the seek
/// bar and the video player.
func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let total = Int(seconds)
    let minutes = total / 60
    let secs = total % 60
    let hours = total / 3600
    if hours > 0 {
        return String(format: "%d:%02d:%02d", hours, minutes % 60, secs)
    }
    return String(format: "%d:%02d", minutes, secs)
}

// MARK: - Up Next panel

/// The queue ahead, in play order: title "待播清单" + remaining
/// count + shuffle / repeat capsule toggles; each row is a 44pt
/// cover + title / artist + duration. Long-press removes a track
/// from the queue. Empty state: "没有待播歌曲".
struct UpNextPanelView: View {
    @ObservedObject var player: PlayerViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(L.string("nowplaying.upNext"))
                    .font(.headline)
                    .foregroundStyle(.white)
                Text(String(format: L.string("nowplaying.upNext.remaining"), player.upNextTracks.count))
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.6))
                Spacer()
                capsuleToggle(
                    label: L.string("nowplaying.shuffle"),
                    systemName: "shuffle",
                    isOn: player.queue?.isShuffling == true
                ) {
                    player.toggleShuffle()
                }
                capsuleToggle(
                    label: repeatLabel,
                    systemName: repeatIcon,
                    isOn: player.queue?.repeatMode != .off
                ) {
                    player.cycleRepeatMode()
                }
            }
            .padding(.bottom, 10)
            if player.upNextTracks.isEmpty {
                Text(L.string("nowplaying.upNext.empty"))
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(player.upNextTracks, id: \.index) { entry in
                            upNextRow(entry.track, index: entry.index)
                        }
                    }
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

    private func capsuleToggle(label: String, systemName: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: systemName)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(isOn ? .white.opacity(0.9) : .white.opacity(0.16), in: Capsule())
                .foregroundStyle(isOn ? .black : .white)
        }
    }

    private func upNextRow(_ track: PlaylistTrack, index: Int) -> some View {
        Button {
            player.playTrack(at: index)
        } label: {
            HStack(spacing: 10) {
                if let cover = track.coverURL {
                    AsyncImage(url: cover) { image in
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
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.title)
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if let artist = track.displayArtist {
                        Text(artist)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.5))
                            .lineLimit(1)
                    }
                }
                Spacer()
                if let duration = track.durationSeconds {
                    Text(formatTime(duration))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.5))
                        .monospacedDigit()
                }
            }
            .padding(.vertical, 6)
        }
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
    @ObservedObject var player: PlayerViewModel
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

// MARK: - Live display size (1.0.15)

/// Reports the size of the display actually showing the app.
/// On iPhone Duo the cover's container can be the OTHER
/// display's size: UIKit keeps the old orientation/size when
/// the phone folds or unfolds until it is asked to re-evaluate
/// (Yingxia's RootView comment, #3094 — it calls
/// `PlayerOrientation.refresh()` on the size-class change to
/// regular/regular for exactly this). The 1.0.11/1.0.12 readers
/// read the key window / the view's own window, which is the
/// stale one; this reads the foreground-active scene's screen
/// instead (LCDuoGeometry: prefer the foreground-active scene
/// when there are two), and re-reads on layout, trait change
/// and scene activation — and asks UIKit to re-evaluate the
/// orientation whenever the size changes, so the stale window
/// is corrected instead of merely observed.
private struct LiveDisplaySizeReader: UIViewRepresentable {
    var onChange: (CGSize) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onChange: onChange)
    }

    func makeUIView(context: Context) -> DisplaySizeView {
        let view = DisplaySizeView()
        view.coordinator = context.coordinator
        context.coordinator.view = view
        return view
    }

    func updateUIView(_ uiView: DisplaySizeView, context: Context) {
        uiView.refresh()
    }

    final class Coordinator {
        var onChange: (CGSize) -> Void
        weak var view: DisplaySizeView?
        private var observers: [NSObjectProtocol] = []

        init(onChange: @escaping (CGSize) -> Void) {
            self.onChange = onChange
            // A fold / unfold changes which scene is active;
            // the view gets no layout callback for that, so
            // listen for the scene activation directly.
            let center = NotificationCenter.default
            observers.append(center.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) { [weak self] _ in
                self?.view?.refresh()
            })
            observers.append(center.addObserver(forName: UIScene.willDeactivateNotification, object: nil, queue: .main) { [weak self] _ in
                self?.view?.refresh()
            })
            observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                self?.view?.refresh()
            })
        }

        deinit {
            observers.forEach { NotificationCenter.default.removeObserver($0) }
        }

        /// Reported on the next runloop turn: the refresh can
        /// fire from inside a layout pass, and the state update
        /// must not run during SwiftUI's view update.
        func report(_ size: CGSize) {
            DispatchQueue.main.async { [onChange] in onChange(size) }
        }
    }

    final class DisplaySizeView: UIView {
        weak var coordinator: Coordinator?
        private var lastSize: CGSize = .zero

        override func didMoveToWindow() {
            super.didMoveToWindow()
            refresh()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            refresh()
        }

        override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
            super.traitCollectionDidChange(previousTraitCollection)
            refresh()
        }

        func refresh() {
            let size = Self.currentSize()
            guard size.width > 0, size != lastSize else { return }
            lastSize = size
            coordinator?.report(size)
            // Ask UIKit to re-evaluate the orientation (Yingxia
            // #3094): if the window is still the other
            // display's size, this is what corrects it.
            UIViewController.attemptRotationToDeviceOrientation()
        }

        /// The foreground-active scene's screen — the display
        /// the user is actually looking at. Falls back to the
        /// first scene; `.zero` when there is no scene yet.
        static func currentSize() -> CGSize {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let active = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
            if let screen = active?.screen {
                return screen.bounds.size
            }
            return .zero
        }
    }
}
