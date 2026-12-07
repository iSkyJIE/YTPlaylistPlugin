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
//     #EE3333), fixed 390x812 design scaled to fit. Top bar
//     (close / title + "artist — album" / AirPlay / Up Next /
//     menu, 36pt knob buttons) → 296pt turntable (cover at the
//     centre, drag it to seek) → big time 58pt (minutes black,
//     seconds grey) + "Ends in / Next song in" → waveform +
//     lyrics 178pt (simplified waveform bars from playback
//     progress, NOT a real spectrum) → transport capsule
//     (previous 56 / play 68 black circle / next 56) → shuffle
//     and repeat cards (red switch + next song / repeat mode).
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
struct GlassSkinView: View {
    @ObservedObject var player: PlayerViewModel
    @State private var tapScale = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let cover = player.currentTrack?.coverURL {
                    AsyncImage(url: cover) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color(.systemGray6)
                    }
                    .blur(radius: 60)
                    .scaleEffect(1.4)
                } else {
                    Color(.systemGray6)
                }
                Color.black.opacity(0.25)
                VStack(spacing: 0) {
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
                        AirPlayButton()
                            .frame(width: 40, height: 40)
                            .accessibilityLabel(L.string("nowplaying.airPlay"))
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, geo.safeAreaInsets.top + 8)
                    Spacer()
                    glassPanel(geo: geo)
                        .padding(.horizontal, 16)
                        .padding(.bottom, geo.safeAreaInsets.bottom + 12)
                        .scaleEffect(tapScale ? 0.98 : 1)
                        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: tapScale)
                        .onTapGesture {
                            tapScale = true
                            Task {
                                try? await Task.sleep(for: .milliseconds(120))
                                tapScale = false
                            }
                        }
                }
            }
        }
        .preferredColorScheme(.dark)
        .foregroundStyle(.white)
        .ignoresSafeArea()
    }

    /// The thick glass panel: translucent glass on top, near-
    /// black panel below. Height clamps to 420–620pt.
    private func glassPanel(geo: GeometryProxy) -> some View {
        let height = min(620, max(420, geo.size.height * 0.58))
        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L.string("nowplaying.playingNow"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.7))
                Text(player.currentTrack?.title ?? "")
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(player.currentTrack?.artist ?? L.string("player.unknownArtist"))
                    .font(.system(size: 16))
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
                Text(glassInfoLine)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(2)
                if let next = player.upNextTracks.first {
                    Text(String(format: L.string("nowplaying.glass.nextUp"), next.track.title))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            .background(tintOverlay)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(formatTime(player.currentTime))
                        .font(.system(size: 40, weight: .bold))
                        .foregroundStyle(Color(red: 0.93, green: 0.2, blue: 0.2))
                        .monospacedDigit()
                    Text("/ " + formatTime(player.duration))
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.5))
                        .monospacedDigit()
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
                VolumeBar()
                glassLyrics
            }
            .padding(20)
            .background(Color.black.opacity(0.85))
        }
        .frame(maxWidth: 560)
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: 34))
    }

    /// The glass tint from settings (0 = light, 1 = dark):
    /// a light wash below the middle, a dark wash above it.
    private var tintOverlay: some View {
        let tint = player.glassTint
        if tint < 0.5 {
            return AnyView(Color.white.opacity((0.5 - tint) * 0.3))
        }
        return AnyView(Color.black.opacity((tint - 0.5) * 0.5))
    }

    /// Album / quality / failure / channel info line.
    private var glassInfoLine: String {
        var parts: [String] = []
        if let album = player.currentTrack?.album { parts.append(album) }
        if let errorKey = player.errorKey {
            parts.append(L.string(errorKey))
        } else if player.isResolving {
            parts.append(L.string("nowplaying.resolving"))
        } else if let quality = player.audioSourceLabel {
            parts.append(quality)
        }
        return parts.joined(separator: " · ")
    }

    /// Four lyric lines around the current one (current bright,
    /// the rest dimmed); empty state when there is no lyric.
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
                            .font(.subheadline)
                            .foregroundStyle(index == current ? .white : .white.opacity(0.45))
                            .lineLimit(1)
                    }
                }
            } else {
                Text(L.string("lyrics.none"))
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.45))
            }
        }
        .frame(height: 88, alignment: .top)
    }
}

// MARK: - Studio skin (Pro)

/// Yingxia's `MusicStudioPhone`: a light console, fixed 390x812
/// design scaled to fit.
struct StudioSkinView: View {
    @ObservedObject var player: PlayerViewModel
    @State private var showingQueue = false
    @State private var lastDragAngle: CGFloat?
    @State private var dragStartTime: Double?

    private let designWidth: CGFloat = 390
    private let designHeight: CGFloat = 812
    private let ink = Color(red: 0.07, green: 0.07, blue: 0.07)
    private let studioRed = Color(red: 0.93, green: 0.2, blue: 0.2)

    var body: some View {
        GeometryReader { geo in
            let scale = min(geo.size.width / designWidth, geo.size.height / designHeight)
            ZStack {
                Color(red: 0.925, green: 0.925, blue: 0.941)
                VStack(spacing: 0) {
                    topBar
                    turntable
                        .padding(.top, 18)
                    timeRow
                        .padding(.top, 20)
                    waveformLyrics
                        .padding(.top, 18)
                    transportCapsule
                        .padding(.top, 20)
                    cardsRow
                        .padding(.top, 16)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 24)
                .padding(.top, 16)
                .padding(.bottom, 24)
                .frame(width: designWidth, height: designHeight)
                .scaleEffect(scale)
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .preferredColorScheme(.light)
        .ignoresSafeArea()
    }

    // MARK: Top bar

    /// Close / title + "artist — album" / AirPlay / Up Next /
    /// menu, all 36pt knob round buttons.
    private var topBar: some View {
        HStack(spacing: 12) {
            knobButton(systemName: "chevron.down") {
                player.closeNowPlaying()
            }
            VStack(spacing: 2) {
                Text(player.currentTrack?.title ?? "")
                    .font(.headline)
                    .foregroundStyle(ink)
                    .lineLimit(1)
                Text(studioSubtitle)
                    .font(.caption)
                    .foregroundStyle(ink.opacity(0.55))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            AirPlayKnob()
            knobButton(systemName: "list.bullet") {
                showingQueue.toggle()
            }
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
                    .background(.white, in: Circle())
                    .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
            }
        }
    }

    private var studioSubtitle: String {
        var parts: [String] = []
        if let artist = player.currentTrack?.artist { parts.append(artist) }
        if let album = player.currentTrack?.album { parts.append(album) }
        return parts.joined(separator: " — ")
    }

    private func knobButton(systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 16))
                .foregroundStyle(ink)
                .frame(width: 36, height: 36)
                .background(.white, in: Circle())
                .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
        }
    }

    /// AirPlay as a knob: the route picker, tinted ink, inside
    /// the same 36pt white circle.
    private func AirPlayKnob() -> some View {
        ZStack {
            Circle()
                .fill(.white)
                .frame(width: 36, height: 36)
                .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
            StudioAirPlayButton()
                .frame(width: 36, height: 36)
        }
    }

    // MARK: Turntable

    /// 296pt disc, cover at the centre. Dragging the disc seeks:
    /// a full turn is the whole track.
    private var turntable: some View {
        ZStack {
            Circle()
                .fill(Color(red: 0.1, green: 0.1, blue: 0.1))
                .overlay {
                    ZStack {
                        ForEach([0.55, 0.68, 0.81, 0.93], id: \.self) { fraction in
                            Circle()
                                .stroke(Color.white.opacity(0.1), lineWidth: 1)
                                .scaleEffect(fraction)
                        }
                    }
                }
                .shadow(color: .black.opacity(0.2), radius: 12, y: 6)
            if let cover = player.currentTrack?.coverURL {
                AsyncImage(url: cover) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.secondary.opacity(0.2)
                }
                .clipShape(Circle())
                .frame(width: 148, height: 148)
            } else {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 148, height: 148)
            }
            Circle()
                .fill(.white)
                .frame(width: 10, height: 10)
        }
        .frame(width: 296, height: 296)
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { value in
                let centre = CGPoint(x: 148, y: 148)
                let angle = atan2(value.location.y - centre.y, value.location.x - centre.x)
                if dragStartTime == nil { dragStartTime = player.currentTime }
                if let last = lastDragAngle {
                    var delta = angle - last
                    if delta > .pi { delta -= 2 * .pi }
                    if delta < -.pi { delta += 2 * .pi }
                    let total = max(player.duration, 0)
                    if total > 0 {
                        let target = min(total, max(0, player.currentTime + Double(delta) / (2 * .pi) * total))
                        player.seek(to: target)
                    }
                }
                lastDragAngle = angle
            }
            .onEnded { _ in
                lastDragAngle = nil
                dragStartTime = nil
            })
    }

    // MARK: Time

    /// Big time 58pt (minutes black, seconds grey) + "Ends in /
    /// Next song in" on the right.
    private var timeRow: some View {
        HStack(alignment: .bottom) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text("\(Int(player.currentTime) / 60)")
                    .font(.system(size: 58, weight: .bold, design: .rounded))
                    .foregroundStyle(ink)
                Text(":")
                    .font(.system(size: 58, weight: .bold, design: .rounded))
                    .foregroundStyle(ink.opacity(0.4))
                Text(String(format: "%02d", Int(player.currentTime) % 60))
                    .font(.system(size: 58, weight: .bold, design: .rounded))
                    .foregroundStyle(ink.opacity(0.4))
            }
            .monospacedDigit()
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text(String(format: L.string("studio.endsIn"), formatTime(max(0, player.duration - player.currentTime))))
                    .font(.caption)
                    .foregroundStyle(ink.opacity(0.55))
                if let next = player.upNextTracks.first {
                    Text(String(format: L.string("studio.nextSong"), next.track.title))
                        .font(.caption)
                        .foregroundStyle(ink.opacity(0.55))
                        .lineLimit(1)
                }
            }
        }
    }

    // MARK: Waveform + lyrics

    /// 178pt: simplified waveform bars (heights from playback
    /// progress — a stylised bar row, NOT a real spectrum) with
    /// the current lyric line over it; or the queue when the
    /// Up Next knob is on.
    private var waveformLyrics: some View {
        ZStack {
            if showingQueue {
                queueList
            } else {
                waveform
                if let store = player.lyricsStore,
                   let lyrics = store.lyrics, !lyrics.lines.isEmpty,
                   let index = store.lineIndex(at: player.currentTime + store.timeOffset) {
                    Text(store.displayText(lyrics.lines[index].text))
                        .font(.headline)
                        .foregroundStyle(ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                } else {
                    Text(L.string("lyrics.none"))
                        .font(.subheadline)
                        .foregroundStyle(ink.opacity(0.4))
                }
            }
        }
        .frame(height: 178)
    }

    /// 48 bars; bars before the playhead are red, after it grey.
    private var waveform: some View {
        let total = max(player.duration, 0)
        let progress = total > 0 ? min(1, max(0, player.currentTime / total)) : 0
        return HStack(alignment: .center, spacing: 3) {
            ForEach(0..<48, id: \.self) { index in
                let height = 10 + 26 * abs(sin(Double(index) * 1.7 + 0.6))
                RoundedRectangle(cornerRadius: 2)
                    .fill(Double(index) / 48 < progress ? studioRed : ink.opacity(0.2))
                    .frame(width: 4, height: CGFloat(height))
            }
        }
    }

    private var queueList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(player.upNextTracks, id: \.index) { entry in
                    Button {
                        player.playTrack(at: entry.index)
                    } label: {
                        HStack {
                            Text(entry.track.title)
                                .font(.subheadline)
                                .foregroundStyle(ink)
                                .lineLimit(1)
                            Spacer()
                            if let duration = entry.track.durationSeconds {
                                Text(formatTime(duration))
                                    .font(.caption)
                                    .foregroundStyle(ink.opacity(0.5))
                                    .monospacedDigit()
                            }
                        }
                        .padding(.vertical, 5)
                    }
                }
                if player.upNextTracks.isEmpty {
                    Text(L.string("nowplaying.upNext.empty"))
                        .font(.subheadline)
                        .foregroundStyle(ink.opacity(0.5))
                }
            }
        }
    }

    // MARK: Transport

    /// Transport capsule: previous 56pt / play 68pt black circle
    /// / next 56pt.
    private var transportCapsule: some View {
        HStack(spacing: 28) {
            Button {
                player.previousTrack()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(ink)
                    .frame(width: 56, height: 56)
            }
            Button {
                if player.errorKey != nil {
                    player.retryCurrentTrack()
                } else {
                    player.togglePlayPause()
                }
            } label: {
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
            .frame(width: 68, height: 68)
            .background(ink, in: Circle())
            Button {
                player.nextTrack()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(ink)
                    .frame(width: 56, height: 56)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(.white, in: Capsule())
        .shadow(color: .black.opacity(0.08), radius: 8, y: 4)
    }

    // MARK: Cards

    /// Shuffle + repeat cards: red switch + next song / repeat
    /// mode.
    private var cardsRow: some View {
        HStack(spacing: 12) {
            studioCard(title: L.string("nowplaying.shuffle")) {
                Text(player.upNextTracks.first?.track.title ?? L.string("nowplaying.upNext.empty"))
                    .font(.caption)
                    .foregroundStyle(ink.opacity(0.55))
                    .lineLimit(1)
            } trailing: {
                Toggle("", isOn: Binding(
                    get: { player.queue?.isShuffling == true },
                    set: { _ in player.toggleShuffle() }
                ))
                .labelsHidden()
                .tint(studioRed)
            }
            studioCard(title: L.string("nowplaying.menu.repeat")) {
                Text(repeatModeText)
                    .font(.caption)
                    .foregroundStyle(ink.opacity(0.55))
                    .lineLimit(1)
            } trailing: {
                Button {
                    player.cycleRepeatMode()
                } label: {
                    Capsule()
                        .fill(player.queue?.repeatMode != .off ? studioRed : Color.gray.opacity(0.4))
                        .frame(width: 51, height: 31)
                        .overlay(alignment: player.queue?.repeatMode != .off ? .trailing : .leading) {
                            Circle()
                                .fill(.white)
                                .frame(width: 27, height: 27)
                                .padding(2)
                        }
                }
            }
        }
    }

    private var repeatModeText: String {
        switch player.queue?.repeatMode ?? .off {
        case .off: return L.string("nowplaying.repeat.off")
        case .all: return L.string("nowplaying.repeat.all")
        case .one: return L.string("nowplaying.repeat.one")
        }
    }

    private func studioCard<Content: View, Trailing: View>(
        title: String,
        @ViewBuilder content: () -> Content,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ink)
                content()
            }
            Spacer()
            trailing()
        }
        .padding(12)
        .background(.white, in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.06), radius: 6, y: 3)
    }
}

/// AirPlay picker tinted ink, for the studio top bar.
private struct StudioAirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.activeTintColor = UIColor(red: 0.07, green: 0.07, blue: 0.07, alpha: 1)
        picker.tintColor = UIColor(red: 0.07, green: 0.07, blue: 0.07, alpha: 0.6)
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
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
                    Text(player.currentTrack?.artist ?? L.string("player.unknownArtist"))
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
