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
//     AirPlay top-right. Tint follows settings.glassTint.
//     Ripple: Metal ripple is not available in the plugin, so a
//     tap does a small spring scale on the panel instead — see
//     the report; the gap is recorded there.
//   - studio (Pro): light console (#ECECF0 / ink #121212 / red
//     #EE3333), Yingxia's Mac two-column design 1020x608
//     scaled to fit (scale min(1.25, (w-80)/1020, (h-120)/608),
//     floored at 0.6, offset y 12). Left: 440pt turntable (the
//     cover as the record, tonearm swinging with the song,
//     volume knob, drag to seek) over transport (previous /
//     play 64 ink / next in a white capsule) + volume ruler.
//     Right (516): title 17 + byline 13 with close / queue /
//     menu knobs (36pt), big time 100pt, "Ends in / Next song
//     in", then lyrics over a dot wave with a red NOW line.
//     Shuffle / Repeat are alarm-style cards (red switch +
//     next song / repeat mode).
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
struct GlassSkinView: View {
    @ObservedObject var player: PlayerViewModel
    @State private var showsQueue = false

    /// Yingxia's `MusicGlassPhone.card(in:insets:)` (GPL-3.0).
    private static func card(in canvas: CGSize, insets: EdgeInsets) -> CGRect {
        let width = min(560, canvas.width - 24)
        let bottom = canvas.height - max(insets.bottom, 12) - 2
        let height = min(620, max(420, canvas.height - insets.top - 230))
        return CGRect(x: ((canvas.width - width) / 2).rounded(), y: (bottom - height).rounded(), width: width, height: height)
    }

    var body: some View {
        GeometryReader { geo in
            let insets = geo.safeAreaInsets
            let card = Self.card(in: geo.size, insets: insets)
            ZStack(alignment: .topLeading) {
                scene
                VStack(spacing: 0) {
                    songPane(roomy: card.height > 560)
                        .frame(height: card.height * 0.38)
                    controlPane
                }
                .frame(width: card.width, height: card.height)
                .glassSurface(lensTint, in: RoundedRectangle(cornerRadius: 34, style: .circular))
                .offset(x: card.minX, y: card.minY)
                topBar
                    .padding(.horizontal, 16)
                    .padding(.top, insets.top + 6)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .preferredColorScheme(.dark)
        .foregroundStyle(.white)
        .ignoresSafeArea()
        .sheet(isPresented: $showsQueue) {
            UpNextPanelView(player: player)
                .padding(.horizontal, 28)
                .padding(.top, 28)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .preferredColorScheme(.dark)
        }
    }

    /// The scene behind the slab: the cover blurred to fill the
    /// screen (Yingxia draws it once as `GlassPhoneScene`); a
    /// dark gradient before the cover arrives.
    private var scene: some View {
        Group {
            if let cover = player.currentTrack?.coverURL {
                AsyncImage(url: cover) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color(.systemGray6)
                }
                .blur(radius: 60)
                .scaleEffect(1.4)
            } else {
                LinearGradient(colors: [Color(white: 0.28), Color(white: 0.08)], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            AirPlayButton()
                .frame(width: 40, height: 40)
                .glassSurface(.regular, in: Circle())
                .accessibilityLabel(L.string("nowplaying.airPlay"))
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }

    /// The lens tint from settings (0 = light, 1 = dark), as a
    /// faint wash on the glass (Yingxia `LiquidGlass` tint).
    private var lensTint: GlassStyle {
        let tint = player.glassTint
        if tint < 0.5 {
            return .regular.tint(Color.white.opacity((0.5 - tint) * 0.3))
        }
        return .regular.tint(Color.black.opacity((tint - 0.5) * 0.5))
    }

    /// The song pane (Yingxia `MusicGlassPhone.songPane`): the
    /// clear glass over the scene.
    private func songPane(roomy: Bool) -> some View {
        let next = player.upNextTracks.first
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(L.string("nowplaying.playingNow"))
                    .textCase(.uppercase)
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(1.6)
                    .foregroundStyle(.white.opacity(0.7))
                Spacer()
                glassMenu
                    .frame(width: 34, height: 34)
                    .contentShape(.rect)
                    .offset(y: -8)
            }
            Text(player.currentTrack?.title ?? "")
                .font(.system(size: 26, weight: .bold))
                .lineLimit(roomy ? 2 : 1)
                .minimumScaleFactor(0.7)
            Text(player.currentTrack?.displayArtist ?? L.string("player.unknownArtist"))
                .font(.system(size: 16))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 7) {
                if let errorKey = player.errorKey {
                    infoRow("exclamationmark.triangle", L.string(errorKey))
                } else if player.isResolving {
                    infoRow("antenna.radiowaves.left.and.right", L.string("nowplaying.resolving"))
                } else if let album = player.currentTrack?.album, !album.isEmpty, album != player.currentTrack?.title {
                    infoRow("opticaldisc", album)
                }
                if let quality = player.audioSourceLabel {
                    infoRow("waveform", quality)
                }
            }
            .padding(.top, 12)
            Spacer(minLength: 8)
            Button { showsQueue = true } label: {
                HStack(spacing: 10) {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 18)
                        .foregroundStyle(.white.opacity(0.7))
                    Text(L.string("nowplaying.upNext"))
                        .font(.system(size: 14, weight: .semibold))
                    Text(next?.track.title ?? L.string("nowplaying.upNext.empty"))
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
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

    private func infoRow(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 18)
                .foregroundStyle(.white.opacity(0.7))
            Text(text)
                .font(.system(size: 14))
                .lineLimit(1)
        }
    }

    /// The "..." menu (Yingxia's `menu` in the song pane): the
    /// core actions available on the player.
    private var glassMenu: some View {
        Menu {
            Button { player.toggleLikeCurrentTrack() } label: {
                Label(L.string(player.isCurrentTrackLiked ? "favorites.unlike" : "favorites.like"), systemImage: player.isCurrentTrackLiked ? "heart.fill" : "heart")
            }
            if player.showsVideoAction {
                Button { player.videoPresented = true } label: {
                    Label(L.string("nowplaying.menu.openInVideoPlayer"), systemImage: "play.rectangle")
                }
            }
            if let track = player.currentTrack {
                Button { Task { await player.download(track: track) } } label: {
                    Label(L.string("nowplaying.menu.download"), systemImage: "arrow.down.circle")
                }
            }
            Button(role: .destructive) { player.stop() } label: {
                Label(L.string("player.stop"), systemImage: "xmark")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 20, weight: .bold))
        }
        .accessibilityLabel(L.string("player.more"))
    }

    /// The dark panel (Yingxia `MusicGlassPhone.controlPane`).
    private var controlPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(formatTime(player.currentTime))
                .font(.system(size: 40, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(Color(red: 0.96, green: 0.26, blue: 0.19))
                .contentTransition(.numericText())
            SeekBar(player: player)
                .padding(.top, 4)
            transport
                .padding(.top, 8)
            HStack(spacing: 12) {
                Image(systemName: "speaker.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.6))
                VolumeBar()
                Image(systemName: "speaker.wave.3.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.6))
            }
            .padding(.top, 14)
            glassLyrics
                .shadow(color: .black.opacity(0.7), radius: 4)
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
        .background {
            // Near-black, easing in from the clear glass above
            // (Yingxia's control-pane background, minus the dot
            // field, which needs the LiquidGlass sampler).
            UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 34, bottomTrailingRadius: 34, topTrailingRadius: 0, style: .circular)
                .fill(Color.black.opacity(0.93))
                .mask {
                    LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.5), location: 0.16), .init(color: .black, location: 0.32)], startPoint: .top, endPoint: .bottom)
                }
        }
    }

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
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// The 64pt white play button (Yingxia `MusicSkinPlayButton`
    /// diameter 64, white fill, black ink).
    private var playButton: some View {
        Button {
            if player.errorKey != nil {
                player.retryCurrentTrack()
            } else {
                player.togglePlayPause()
            }
        } label: {
            Group {
                if player.isResolving {
                    ProgressView()
                        .tint(.black)
                } else {
                    Image(systemName: player.errorKey != nil ? "arrow.clockwise" : (player.isPlaying ? "pause.fill" : "play.fill"))
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(.black)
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

    /// Four lyric lines around the current one (Yingxia
    /// `MusicSkinLyrics` lines 4, before 1, size 15, current
    /// 18); empty state when there is no lyric.
    private var glassLyrics: some View {
        Group {
            if let store = player.lyricsStore,
               let lyrics = store.lyrics, !lyrics.lines.isEmpty {
                let current = store.lineIndex(at: player.currentTime + store.timeOffset) ?? 0
                let start = max(0, min(current - 1, lyrics.lines.count - 4))
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(start..<min(start + 4, lyrics.lines.count), id: \.self) { index in
                        let line = lyrics.lines[index]
                        Text(store.displayText(line.text))
                            .font(.system(size: index == current ? 18 : 15))
                            .foregroundStyle(index == current ? .white : .white.opacity(0.68))
                            .lineLimit(1)
                    }
                }
            } else {
                Text(L.string("lyrics.none"))
                    .font(.system(size: 15))
                    .foregroundStyle(.white.opacity(0.68))
            }
        }
    }
}

// MARK: - Studio skin (Pro)

/// Yingxia's `MusicStudioNowPlaying` (GPL-3.0 — structure
/// copied with attribution; this plugin is AGPL-3.0): the Mac
/// two-column layout, design 1020x608 — deck 440 left with
/// the song's info beside it (516), transport + volume ruler
/// under the deck with Shuffle / Repeat beside them. Scale =
/// min(1.25, (width-80)/1020, (height-120)/608), offset y 12.
/// Yingxia floors the scale at 0.6 — dropped here: the floor
/// assumes a Mac-width window, and on the Duo outer screen
/// (~402pt) it renders 612pt wide and overflows both sides
/// (the 1.0.10 bug). Without the floor the design scales to
/// fit every morphology.
///
/// Plugin deviations from the Mac file, both forced by the
/// plugin running full-screen on an iPhone: the info row
/// gains a close knob at its left (the Mac relies on the
/// window chrome; the other skins all close with a knob),
/// and there is no AirPlay knob in the info row (AirPlay
/// stays in the standard skin and Control Center). The
/// turntable's Figma layers (VinylBase / VinylArm /
/// VinylOverlay / VinylSpindle images) are not in this repo,
/// so the body, record, grooves and arm are drawn with
/// shapes at Yingxia's exact design coordinates; the dot
/// wave stands in for HeroDotGrid (no audio-level tap in
/// the plugin) and the volume knob + ruler drive the system
/// volume through the existing VolumeBridge.
struct StudioSkinView: View {
    @ObservedObject var player: PlayerViewModel
    @State private var showingQueue = false
    @StateObject private var volumeBridge = VolumeBridge()

    /// Yingxia's exact design numbers (`MusicStudioNowPlaying`).
    private static let designWidth: CGFloat = 1020
    private static let deck: CGFloat = 440
    private static let gap: CGFloat = 18
    private static let lower: CGFloat = 150
    /// design.width - deck - 64: the two columns sit 64 apart.
    private static let right: CGFloat = 516
    private static let columnGap: CGFloat = 64
    /// deck + gap + lower.
    private static var designHeight: CGFloat { deck + gap + lower }

    private let ink = Color(white: 0.07)
    private let studioGrey = Color(white: 0.55)
    private let studioRed = Color(red: 0.93, green: 0.2, blue: 0.2)

    /// The system volume, through the hidden MPVolumeView
    /// (the same VolumeBridge the standard page's VolumeBar
    /// uses).
    private var volumeBinding: Binding<Double> {
        Binding(get: { Double(volumeBridge.volume) }, set: { volumeBridge.setVolume(Float($0)) })
    }

    var body: some View {
        GeometryReader { proxy in
            let scale = min(1.25, (proxy.size.width - 80) / Self.designWidth, (proxy.size.height - 120) / Self.designHeight)
            ZStack {
                StudioBackdropView()
                VStack(spacing: Self.gap) {
                    HStack(alignment: .top, spacing: Self.columnGap) {
                        StudioTurntableView(player: player, volume: volumeBinding, side: Self.deck)
                        infoColumn
                            .frame(width: Self.right, height: Self.deck)
                    }
                    HStack(alignment: .top, spacing: Self.columnGap) {
                        VStack(spacing: 14) {
                            transport
                            StudioVolumeView(level: volumeBinding)
                        }
                        .frame(width: Self.deck, height: Self.lower)
                        modes
                            .frame(width: Self.right, height: Self.lower)
                    }
                }
                .frame(width: Self.designWidth, height: Self.designHeight)
                // Yingxia floors the effective scale at 0.6
                // (`max(0.6, scale)`): on a small screen the
                // design shrinks but never below 0.6x, so the
                // deck stays usable instead of shrinking to a dot.
                .scaleEffect(max(0.6, scale))
                .frame(width: proxy.size.width, height: proxy.size.height)
                .offset(y: 12)
                HiddenVolumeView(bridge: volumeBridge)
                    .frame(width: 1, height: 1)
                    .opacity(0.01)
            }
        }
        .foregroundStyle(ink)
        .tint(studioRed)
        .preferredColorScheme(.light)
        .ignoresSafeArea()
    }

    // MARK: Info column

    /// Title + byline, queue + menu knobs; big time; ends-in
    /// / next line; the waveform taking what height is left.
    private var infoColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                knobButton(systemName: "chevron.down") {
                    player.closeNowPlaying()
                }
                .accessibilityLabel(L.string("player.close"))
                VStack(alignment: .leading, spacing: 3) {
                    Text(player.currentTrack?.title ?? "")
                        .font(.system(size: 17, weight: .semibold))
                        .lineLimit(1)
                    Text(studioSubtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(studioGrey)
                        .lineLimit(1)
                }
                Spacer(minLength: 16)
                knobButton(systemName: "list.bullet") {
                    showingQueue.toggle()
                }
                .accessibilityLabel(L.string("nowplaying.upNext"))
                .popover(isPresented: $showingQueue, arrowEdge: .bottom) {
                    StudioQueueView(player: player)
                }
                menuKnob
            }
            StudioTimeView(seconds: player.currentTime)
                .padding(.top, 4)
            endsInLine
            StudioWaveformView(player: player)
                .frame(maxHeight: .infinity)
                .padding(.top, 14)
        }
    }

    private var studioSubtitle: String {
        var parts: [String] = []
        if let artist = player.currentTrack?.displayArtist { parts.append(artist) }
        if let album = player.currentTrack?.album { parts.append(album) }
        return parts.joined(separator: " — ")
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
            } else {
                Text(" ")
            }
        }
        .font(.system(size: 14, weight: .medium))
        .monospacedDigit()
        .foregroundStyle(studioGrey)
        .lineLimit(1)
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

    /// The song's menu, in a 36pt knob (like / stop).
    private var menuKnob: some View {
        Menu {
            if player.currentTrack != nil {
                Button {
                    player.toggleLikeCurrentTrack()
                } label: {
                    Label(
                        L.string(player.isCurrentTrackLiked ? "favorites.unlike" : "favorites.like"),
                        systemImage: player.isCurrentTrackLiked ? "heart.fill" : "heart")
                }
            }
            Button(role: .destructive) {
                player.stop()
            } label: {
                Label(L.string("player.stop"), systemImage: "xmark")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 16))
                .foregroundStyle(ink)
                .frame(width: 36, height: 36)
                .background { StudioKnobView(diameter: 36) }
                .contentShape(Circle())
        }
    }

    // MARK: Transport + volume

    /// Previous / play (64pt ink) / next in a white capsule.
    private var transport: some View {
        HStack(spacing: 10) {
            StudioRoundButtonView(symbol: "backward.fill", label: L.string("player.previous")) {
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
                    if player.errorKey != nil {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 28))
                            .foregroundStyle(.white)
                    } else if player.isResolving {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 28))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 64, height: 64)
                .background(ink, in: Circle())
            }
            .buttonStyle(.plain)
            .shadow(color: .black.opacity(0.25), radius: 8, y: 5)
            StudioRoundButtonView(symbol: "forward.fill", label: L.string("player.next")) {
                player.nextTrack()
            }
        }
        .padding(8)
        .background {
            Capsule().fill(Color(white: 0.97))
                .shadow(color: .black.opacity(0.08), radius: 14, y: 8)
                .shadow(color: .white, radius: 6, x: -3, y: -3)
        }
    }

    // MARK: Mode cards

    /// Shuffle, with the next song, and Repeat: the bottom
    /// row, beside the transport.
    private var modes: some View {
        HStack(spacing: 12) {
            modeCard(symbol: "shuffle", title: L.string("nowplaying.shuffle"), on: player.queue?.isShuffling == true,
                     big: player.upNextTracks.first?.track.title ?? L.string("nowplaying.upNext.empty"),
                     foot: shuffleFoot,
                     enabled: (player.queue?.tracks.count ?? 0) > 1,
                     open: { showingQueue = true }) { player.toggleShuffle() }
            modeCard(symbol: repeatSymbol, title: L.string("nowplaying.menu.repeat"), on: player.queue?.repeatMode != .off,
                     big: repeatModeText,
                     foot: String(format: L.string("artist.songsCount"), player.queue?.tracks.count ?? 0),
                     enabled: true) { player.cycleRepeatMode() }
        }
    }

    private var shuffleFoot: String {
        guard let next = player.upNextTracks.first else { return "" }
        var parts: [String] = []
        if let artist = next.track.artist { parts.append(artist) }
        if let duration = next.track.durationSeconds { parts.append(formatTime(duration)) }
        return parts.joined(separator: " · ")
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

    /// A card like an alarm's: a pill naming the mode and its
    /// red switch, then what it means now.
    private func modeCard(symbol: String, title: String, on: Bool, big: String, foot: String, enabled: Bool,
                          open: (() -> Void)? = nil, toggle: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label(title, systemImage: symbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(white: 0.4))
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background {
                        Capsule().fill(Color(white: 0.95))
                            .overlay { Capsule().strokeBorder(Color(white: 0.82), lineWidth: 0.5) }
                    }
                Spacer()
                StudioSwitchView(on: on, action: toggle)
                    .disabled(!enabled)
                    .accessibilityLabel(title)
            }
            Spacer(minLength: 0)
            let words = VStack(alignment: .leading, spacing: 0) {
                Text(big)
                    .font(.system(size: 24, weight: .semibold))
                    .tracking(-0.6)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.top, 14)
                Label(foot, systemImage: "music.note")
                    .font(.system(size: 12))
                    .foregroundStyle(studioGrey)
                    .lineLimit(1)
                    .padding(.top, 4)
            }
            // The next song's card opens Up Next.
            if let open {
                Button(action: open) {
                    words.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                words
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background { StudioCardView(radius: 22) }
    }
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

/// The song as a wave of dots, lyrics over it, times under
/// it (Yingxia's `StudioWaveform`: lyric lines 3, lyrics
/// height 92, current line 19, minimum wave 76, inset 18,
/// times shown). The dot grid stands in for HeroDotGrid —
/// the plugin has no audio-level tap — so the wave moves at
/// a middling height while playing and is a flat line of
/// dots while paused; dots left of the playhead are ink,
/// the rest light, and a red NOW line marks the playhead.
/// Drag across it to seek.
private struct StudioWaveformView: View {
    @ObservedObject var player: PlayerViewModel
    @State private var dragging: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            waveformLyrics
                .frame(height: 92, alignment: .top)
                .clipped()
            GeometryReader { proxy in
                let size = proxy.size
                let progress = player.duration > 0 ? CGFloat(min(1, max(0, (dragging ?? player.currentTime) / player.duration))) : 0
                ZStack(alignment: .leading) {
                    waveCanvas(size: size, progress: progress)
                    Rectangle()
                        .fill(Color(red: 0.93, green: 0.2, blue: 0.2))
                        .frame(width: 2, height: size.height)
                        .offset(x: size.width * progress - 1)
                }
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
            .frame(minHeight: 76, maxHeight: .infinity)
            .padding(.top, 2)
            HStack {
                Text(formatTime(dragging ?? player.currentTime))
                Spacer()
                Text("-" + formatTime(max(0, player.duration - (dragging ?? player.currentTime))) + " / " + (player.duration > 0 ? formatTime(player.duration) : "--:--"))
            }
            .font(.system(size: 12, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(Color(white: 0.5))
            .padding(.top, 6)
        }
        .padding(18)
        .background { StudioCardView(radius: 26) }
    }

    /// The line being sung large, the ones before and after
    /// in grey; the album when there is no lyric.
    private var waveformLyrics: some View {
        Group {
            if let store = player.lyricsStore,
               let lyrics = store.lyrics, !lyrics.lines.isEmpty,
               let current = store.lineIndex(at: player.currentTime + store.timeOffset) {
                let start = max(0, min(current - 1, lyrics.lines.count - 3))
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(start..<min(start + 3, lyrics.lines.count), id: \.self) { index in
                        let line = lyrics.lines[index]
                        Text(store.displayText(line.text))
                            .font(.system(size: index == current ? 19 : 13, weight: index == current ? .semibold : .regular))
                            .foregroundStyle(index == current ? Color(white: 0.07) : Color(white: 0.6))
                            .lineLimit(index == current ? 2 : 1)
                    }
                }
            } else {
                Text(player.currentTrack?.album ?? L.string("lyrics.none"))
                    .font(.system(size: 13))
                    .foregroundStyle(Color(white: 0.6))
                    .lineLimit(1)
            }
        }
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
                    let noise = 0.5 + 0.5 * sinf(x * 25 + time * 0.6) * sinf(x * 9 - time * 0.35)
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

/// The volume on a ruler: ticks, a red marker where it is
/// set, the percentage; drag along it. The speaker mutes
/// and unmutes (Yingxia's `StudioVolume`, driving the
/// system volume through VolumeBridge).
private struct StudioVolumeView: View {
    @Binding var level: Double
    @State private var before: Double?

    var body: some View {
        HStack(spacing: 10) {
            Button {
                if level > 0 { before = level; level = 0 } else { level = before ?? 0.6 }
            } label: {
                Image(systemName: speakerSymbol(level))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color(white: 0.3))
                    .frame(width: 40, height: 40)
                    .background { StudioKnobView(diameter: 40) }
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L.string("player.volume"))
            GeometryReader { proxy in
                let width = proxy.size.width
                ZStack(alignment: .leading) {
                    Canvas { context, size in
                        let count = 48
                        for index in 0...count {
                            let x = 10 + (size.width - 20) * CGFloat(index) / CGFloat(count)
                            let long = index % 6 == 0
                            let length: CGFloat = long ? 9 : 5
                            for top in [true, false] {
                                let y = top ? 6 : size.height - 6 - length
                                context.fill(Path(CGRect(x: x - 0.5, y: y, width: 1, height: length)),
                                             with: .color(Color(white: long ? 0.55 : 0.72)))
                            }
                        }
                    }
                    let x = 10 + (width - 20) * CGFloat(level)
                    Rectangle()
                        .fill(Color(red: 0.93, green: 0.2, blue: 0.2))
                        .frame(width: 2, height: 26)
                        .offset(x: x - 1)
                    Text("\(Int((level * 100).rounded()))%")
                        .font(.system(size: 13, weight: .semibold))
                        .monospacedDigit()
                        .fixedSize()
                        .offset(x: level > 0.8 ? x - 44 : x + 8)
                }
                .frame(height: 40)
                .background { Capsule().fill(Color(white: 0.9)).shadow(color: .white, radius: 1, y: 1) }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    let fraction = (value.location.x - 10) / max(1, width - 20)
                    level = min(1, max(0, Double(fraction)))
                })
            }
            .frame(height: 40)
            .accessibilityElement()
            .accessibilityLabel(L.string("player.volume"))
            .accessibilityValue("\(Int((level * 100).rounded()))%")
            .accessibilityAdjustableAction { direction in
                level = min(1, max(0, level + (direction == .increment ? 0.1 : -0.1)))
            }
        }
        .padding(6)
        .background { Capsule().fill(Color(white: 0.975)).shadow(color: .black.opacity(0.07), radius: 12, y: 6) }
    }

    private func speakerSymbol(_ level: Double) -> String {
        level <= 0 ? "speaker.slash.fill" : level < 0.34 ? "speaker.wave.1.fill" : level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }
}

/// Up Next in the Studio player's light look: the whole
/// queue, the song playing in red and the ones played
/// greyed, scrolled to the song playing. Tap a song to play
/// it (Yingxia's `StudioQueue`, 360x460).
private struct StudioQueueView: View {
    @ObservedObject var player: PlayerViewModel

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
/// component" draws it (Yingxia's `StudioTurntable`): a white
/// square body, the song's cover as the record turning once
/// every 12 s while playing, a white tonearm swinging about
/// its base from the outer groove to the inner one through
/// the song, and a volume knob at the lower left. Drag
/// across it to move through the song.
///
/// The Figma SVG layers (VinylBase / VinylArm / VinylOverlay
/// / VinylSpindle) are not in this repo, so the body, arm
/// and grooves are drawn with shapes — but at Yingxia's
/// exact design coordinates, and the arm's swing uses
/// Yingxia's exact triangle (pivot / centre / needle).
private struct StudioTurntableView: View {
    @ObservedObject var player: PlayerViewModel
    @Binding var volume: Double
    let side: CGFloat
    @State private var dragging: Double?

    /// The design's units: the body, the record's centre and
    /// radius, the arm's pivot and needle where the design
    /// draws it, and the knob's centre.
    private static let bodyRect = CGRect(x: 282.829, y: 307.869, width: 563.263, height: 563.263)
    private static let centre = CGPoint(x: 564.461, y: 589.5)
    private static let radius: CGFloat = 147.483
    private static let pivot = CGPoint(x: 761.145, y: 393.65)
    private static let needle = CGPoint(x: 597.536, y: 658.028)
    private static let knobPoint = CGPoint(x: 374.607, y: 793.102)
    /// The needle's way across the record (from its centre):
    /// the outer groove when the song starts, the inner one
    /// when it ends, and its rest off the record.
    private static let outer: CGFloat = 138, inner: CGFloat = 48, rest: CGFloat = 180
    /// Degrees a second the record turns.
    private static let spin = 30.0

    private var scale: CGFloat { side / Self.bodyRect.width }
    /// A point of the design in this view.
    private func place(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - Self.bodyRect.minX) * scale, y: (point.y - Self.bodyRect.minY) * scale)
    }

    /// The needle swings on a circle about the pivot (the
    /// triangle pivot / centre / needle, as in Yingxia).
    private static var armLength: CGFloat { hypot(needle.x - pivot.x, needle.y - pivot.y) }
    private static var span: CGFloat { hypot(centre.x - pivot.x, centre.y - pivot.y) }
    private static var toCentre: Double { atan2(Double(centre.y - pivot.y), Double(centre.x - pivot.x)) }

    private static func reach(for fraction: Double) -> CGFloat {
        outer - (outer - inner) * CGFloat(min(1, max(0, fraction)))
    }

    /// Where the needle sits with the arm turned to put it
    /// `reach` from the record's centre.
    private func needlePoint(reach: CGFloat) -> CGPoint {
        let cosine = (Self.armLength * Self.armLength + Self.span * Self.span - reach * reach) / (2 * Self.armLength * Self.span)
        let angle = Self.toCentre - acos(Double(min(1, max(-1, cosine))))
        let design = CGPoint(x: Self.pivot.x + Self.armLength * CGFloat(cos(angle)),
                             y: Self.pivot.y + Self.armLength * CGFloat(sin(angle)))
        return place(design)
    }

    /// Where in the song the needle would land with the arm
    /// turned toward `point` (in this view).
    private func songFraction(at point: CGPoint) -> Double {
        let design = CGPoint(x: point.x / scale + Self.bodyRect.minX, y: point.y / scale + Self.bodyRect.minY)
        let off = Self.toCentre - atan2(Double(design.y - Self.pivot.y), Double(design.x - Self.pivot.x))
        let reach = sqrt(max(0, Double(Self.armLength * Self.armLength + Self.span * Self.span) - 2 * Double(Self.armLength * Self.span) * cos(off)))
        return min(1, max(0, (Double(Self.outer) - reach) / Double(Self.outer - Self.inner)))
    }

    var body: some View {
        let total = player.duration
        let fraction = dragging ?? (total > 0 ? player.currentTime / total : 0)
        let down = dragging != nil || player.isPlaying || (player.isResolving && player.currentTrack != nil)
        let needleAt = needlePoint(reach: down ? Self.reach(for: fraction) : Self.rest)
        let pivotAt = place(Self.pivot)
        let centreAt = place(Self.centre)
        let diameter = Self.radius * 2 * scale
        ZStack(alignment: .topLeading) {
            // White body.
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.white)
                .shadow(color: .black.opacity(0.12), radius: 12, y: 6)
            // The record: the cover, turning while playing.
            TimelineView(.animation(minimumInterval: 1 / 60, paused: !player.isPlaying)) { _ in
                let seconds = player.player.currentTime().seconds
                recordArtwork(diameter: diameter)
                    .rotationEffect(.degrees((seconds.isFinite ? seconds : 0) * Self.spin))
            }
            .frame(width: diameter, height: diameter)
            .offset(x: centreAt.x - diameter / 2, y: centreAt.y - diameter / 2)
            // Groove rings over the cover (Yingxia's
            // VinylOverlay, multiply).
            grooveRings(diameter: diameter)
                .frame(width: diameter, height: diameter)
                .offset(x: centreAt.x - diameter / 2, y: centreAt.y - diameter / 2)
            // Spindle.
            Circle()
                .fill(.white)
                .frame(width: 10, height: 10)
                .position(x: centreAt.x, y: centreAt.y)
            // Tonearm.
            tonearm(pivot: pivotAt, needle: needleAt)
            // Volume knob.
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
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 2)
            .onChanged { value in dragging = songFraction(at: value.location) }
            .onEnded { value in
                if total > 0 { player.seek(to: songFraction(at: value.location) * total) }
                dragging = nil
            })
        .animation(dragging == nil ? .spring(response: 0.8, dampingFraction: 0.86) : nil, value: needleAt)
        .accessibilityElement()
        .accessibilityLabel(L.string("studio.dragToSeek"))
        .accessibilityValue(formatTime(fraction * total))
    }

    /// The cover as the record; a dark disc when there is
    /// none.
    private func recordArtwork(diameter: CGFloat) -> some View {
        Group {
            if let cover = player.currentTrack?.coverURL {
                AsyncImage(url: cover) { image in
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

    private func grooveRings(diameter: CGFloat) -> some View {
        let ringColor = player.currentTrack?.coverURL == nil ? Color.white.opacity(0.1) : Color.black.opacity(0.15)
        return ZStack {
            ForEach([0.62, 0.72, 0.82, 0.92], id: \.self) { fraction in
                Circle()
                    .stroke(ringColor, lineWidth: 1)
                    .scaleEffect(fraction)
            }
        }
        .frame(width: diameter, height: diameter)
    }

    /// The arm: a white capsule from its base at the pivot
    /// to the needle, plus the base and the needle tip.
    private func tonearm(pivot: CGPoint, needle: CGPoint) -> some View {
        let angle = atan2(needle.y - pivot.y, needle.x - pivot.x)
        let length = hypot(needle.x - pivot.x, needle.y - pivot.y)
        return ZStack(alignment: .topLeading) {
            Circle()
                .fill(LinearGradient(colors: [Color(white: 1), Color(white: 0.9)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 34, height: 34)
                .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
                .position(x: pivot.x, y: pivot.y)
            Capsule()
                .fill(.white)
                .shadow(color: .black.opacity(0.15), radius: 3, y: 2)
                .frame(width: length, height: 9)
                .rotationEffect(.radians(angle))
                .position(x: (pivot.x + needle.x) / 2, y: (pivot.y + needle.y) / 2)
            Circle()
                .fill(Color(white: 0.2))
                .frame(width: 12, height: 12)
                .position(x: needle.x, y: needle.y)
        }
    }

    /// The knob is the volume: its ticks light up to it, a
    /// mark on the cap points at it, and turning it (drag
    /// around it) sets it. The cap is a reconstruction — the
    /// Figma base layer is not in this repo — sized to sit
    /// inside the tick ring (ticks start 40 units out).
    private func volumeKnob() -> some View {
        let middle = place(Self.knobPoint)
        let level = min(1, max(0, volume))
        let hit = 52 * scale
        return ZStack(alignment: .topLeading) {
            // The cap.
            Circle()
                .fill(LinearGradient(colors: [Color(white: 1), Color(white: 0.92)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 30, height: 30)
                .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
                .position(x: middle.x, y: middle.y)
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

/// Yingxia's turntable, as a 2D approximation: a spinning disc
/// (cover as the label) + the queue as a record-sleeve rack +
/// a glass panel below with song / position / transport. The
/// panel has three states (rack / lyrics / hidden), remembered
/// in AppStorage.
struct TurntableSkinView: View {
    @ObservedObject var player: PlayerViewModel
    @AppStorage("aloha.turntablePanel") private var panelState = "rack"
    @State private var discAngle = 0.0
    /// The sleeve brought forward; tapping it again plays it.
    @State private var frontSleeve: Int?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                VStack(spacing: 0) {
                    topBar
                        .padding(.horizontal, 20)
                        .padding(.top, geo.safeAreaInsets.top + 8)
                    panelSwitcher
                        .padding(.top, 12)
                    if geo.size.width > geo.size.height {
                        HStack(alignment: .center, spacing: 20) {
                            disc(maxSize: min(geo.size.height * 0.52, geo.size.width * 0.5))
                            panelArea(maxWidth: geo.size.width * 0.42, maxHeight: geo.size.height * 0.52)
                        }
                        .padding(.top, 12)
                    } else {
                        disc(maxSize: min(geo.size.width - 40, geo.size.height * 0.38))
                            .padding(.top, 12)
                        panelArea(maxWidth: geo.size.width - 40, maxHeight: geo.size.height * 0.26)
                            .padding(.top, 12)
                    }
                    glassPanel
                        .padding(.horizontal, 20)
                        .padding(.top, 16)
                        .padding(.bottom, geo.safeAreaInsets.bottom + 12)
                    Spacer(minLength: 0)
                }
            }
        }
        .preferredColorScheme(.dark)
        .foregroundStyle(.white)
        .ignoresSafeArea()
        .onReceive(Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()) { _ in
            if player.isPlaying { discAngle += 1.5 }
        }
    }

    private var topBar: some View {
        HStack {
            Button {
                player.closeNowPlaying()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.title3)
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(.white.opacity(0.14), in: Circle())
            }
            .accessibilityLabel(L.string("player.close"))
            Spacer()
            Text(skinStyleName(.turntable))
                .font(.headline)
                .foregroundStyle(.white)
            Spacer()
            AirPlayButton()
                .frame(width: 40, height: 40)
                .accessibilityLabel(L.string("nowplaying.airPlay"))
        }
    }

    /// Rack / lyrics / hidden, remembered.
    private var panelSwitcher: some View {
        Picker(L.string("turntable.panel"), selection: $panelState) {
            Text(L.string("turntable.panel.rack")).tag("rack")
            Text(L.string("turntable.panel.lyrics")).tag("lyrics")
            Text(L.string("turntable.panel.none")).tag("none")
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 320)
    }

    @ViewBuilder
    private func panelArea(maxWidth: CGFloat, maxHeight: CGFloat) -> some View {
        switch panelState {
        case "lyrics":
            if let store = player.lyricsStore, player.currentTrack != nil {
                LyricsPanelView(store: store, player: player, fontSize: 22)
                    .frame(maxWidth: maxWidth, maxHeight: maxHeight)
            } else {
                Text(L.string("lyrics.none"))
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(maxWidth: maxWidth, maxHeight: maxHeight)
            }
        case "none":
            Color.clear
                .frame(maxWidth: maxWidth, maxHeight: maxHeight)
        default:
            rack(maxWidth: maxWidth, maxHeight: maxHeight)
        }
    }

    /// The queue as record sleeves: tap to bring forward, tap
    /// again to play. Wide screens rack vertically, narrow ones
    /// horizontally.
    @ViewBuilder
    private func rack(maxWidth: CGFloat, maxHeight: CGFloat) -> some View {
        let tracks = rackTracks
        if tracks.isEmpty {
            Text(L.string("nowplaying.upNext.empty"))
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.6))
                .frame(maxWidth: maxWidth, maxHeight: maxHeight)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(tracks, id: \.index) { entry in
                        sleeve(entry.track, index: entry.index)
                    }
                }
                .padding(.vertical, 8)
            }
            .frame(maxWidth: maxWidth, maxHeight: maxHeight)
        }
    }

    /// All queue tracks in play order, current first.
    private var rackTracks: [(index: Int, track: PlaylistTrack)] {
        guard let queue = player.queue else { return [] }
        let position = queue.order.firstIndex(of: queue.currentIndex) ?? 0
        let ordered = Array(queue.order.dropFirst(position)) + Array(queue.order.prefix(position))
        return ordered.map { (index: $0, track: queue.tracks[$0]) }
    }

    private func sleeve(_ track: PlaylistTrack, index: Int) -> some View {
        let isFront = frontSleeve == index
        return Button {
            if isFront {
                player.playTrack(at: index)
            } else {
                frontSleeve = index
            }
        } label: {
            ZStack(alignment: .bottom) {
                if let cover = track.coverURL {
                    AsyncImage(url: cover) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.secondary.opacity(0.2)
                    }
                } else {
                    Color.secondary.opacity(0.2)
                }
                LinearGradient(
                    colors: [.clear, .black.opacity(0.6)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                Text(track.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(6)
            }
            .frame(width: 120, height: 120)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .rotationEffect(.degrees(isFront ? 0 : (index % 2 == 0 ? -2 : 2)))
            .scaleEffect(isFront ? 1.12 : 1)
            .shadow(color: .black.opacity(0.5), radius: isFront ? 16 : 8, y: 6)
            .animation(.spring(response: 0.3, dampingFraction: 0.75), value: frontSleeve)
        }
    }

    /// The vinyl disc: black with groove rings, cover as the
    /// label, spindle hole in the middle. Rotates while playing
    /// and stops where it is on pause. Tapping toggles play.
    private func disc(maxSize: CGFloat) -> some View {
        Button {
            player.togglePlayPause()
        } label: {
            ZStack {
                Circle()
                    .fill(Color.black)
                    .overlay {
                        ZStack {
                            ForEach([0.62, 0.72, 0.82, 0.92], id: \.self) { fraction in
                                Circle()
                                    .stroke(Color.white.opacity(0.12), lineWidth: 1)
                                    .scaleEffect(fraction)
                            }
                        }
                    }
                if let cover = player.currentTrack?.coverURL {
                    AsyncImage(url: cover) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.secondary.opacity(0.2)
                    }
                    .clipShape(Circle())
                    .frame(width: maxSize * 0.36, height: maxSize * 0.36)
                } else {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: maxSize * 0.36, height: maxSize * 0.36)
                }
                Circle()
                    .fill(Color.white)
                    .frame(width: 8, height: 8)
            }
            .frame(width: maxSize, height: maxSize)
            .rotationEffect(.degrees(discAngle))
            .shadow(color: .black.opacity(0.6), radius: 16, y: 8)
        }
    }

    /// Glass panel below: song / position / transport.
    private var glassPanel: some View {
        VStack(spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(player.currentTrack?.title ?? "")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(player.currentTrack?.displayArtist ?? L.string("player.unknownArtist"))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                }
                Spacer()
                if let errorKey = player.errorKey {
                    Text(L.string(errorKey))
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }
            }
            SeekBar(player: player)
            HStack {
                Button {
                    player.previousTrack()
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.title2)
                        .foregroundStyle(.white)
                }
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
                            .font(.system(size: 36))
                            .foregroundStyle(.white)
                    } else if player.isResolving {
                        ProgressView()
                            .scaleEffect(1.4)
                            .tint(.white)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 36))
                            .foregroundStyle(.white)
                    }
                }
                Spacer()
                Button {
                    player.nextTrack()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.title2)
                        .foregroundStyle(.white)
                }
            }
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
    }
}
