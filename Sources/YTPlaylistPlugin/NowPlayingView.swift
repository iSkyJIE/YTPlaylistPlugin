// MARK: - Full-screen Now Playing
//
// The mini player (PlayerBar) expands here. Design, after Yingxia
// (jo32/tvbox-silicon, GPL-3.0 — structure studied and adapted;
// this plugin is AGPL-3.0, see VERIFICATION.md §12):
//   - MusicNowPlaying's panel structure: header row (artwork +
//     title + "artist · 3/12" queue line), a drag-from-origin
//     scrubber, a status/source row (audio quality label left,
//     "YouTube" credit right, ViewThatFits falling back to two
//     lines), controls with a prominent play button, and a "more"
//     menu holding the extra actions.
//   - MusicVideoViews' "Play Music Video" action: one button
//     (play.rectangle in the controls row) plus one menu item
//     (music.note.tv), opening a full-screen video player with a
//     single URL.
//   - MusicScrubber's seek behaviour: a drag moves from where the
//     song is by the finger's travel (a touch away from the thumb
//     does not jump there); only a tap goes to its point.
//
// The Apple Music look Jack approved stays: blurred-cover
// background with a darkening gradient, white text in light AND
// dark mode (a media surface, not a document surface), large
// poster artwork that springs on play/pause. Video is NOT in the
// artwork area any more (1.0.4): the poster is always the cover,
// and "Play Video" opens the separate full-screen video player.
//
// Sizing is relative (GeometryReader, container proportions) — no
// fixed widths, so it fits all six iPhone Duo morphologies.
// Keep PlayerViewModel the single source of truth; this view only
// reads and sends commands.

import SwiftUI
import UIKit
import AVFoundation

struct NowPlayingView: View {
    @ObservedObject var player: PlayerViewModel

    /// Whether the artwork area shows the lyrics panel instead
    /// (Phase 4). Per-view state: closing Now Playing resets it.
    @State private var showingLyrics = false
    /// Turntable rotation in degrees (Phase 4): advanced by a
    /// timer while playing, so the disc spins at a steady rate
    /// and stops where it is on pause.
    @State private var discAngle = 0.0

    /// The glass style (settings): a heavier Liquid Glass
    /// treatment of the same layout — a material layer over the
    /// blurred cover, a lighter darkening gradient, and a glass
    /// rim on the artwork. The standard style is unchanged.
    private var isGlass: Bool { player.playerStyle == .glass }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                background
                // The content — never the background — respects the
                // safe area: on the Duo the side bar (inner
                // landscape) and the Dynamic Island / status pill
                // eat real space on the leading/trailing/top edges.
                // 1.0.2 ignored them, so the whole column was pushed
                // right and ran off the trailing edge in every
                // morphology, not just landscape.
                content(geo: geo)
            }
        }
    }

    /// Portrait / landscape branch. Both use relative sizing only:
    /// artwork is a square fitted into a box derived from the
    /// container — never a fixed width, never a fixed chrome
    /// constant — so nothing can overflow the visible area.
    @ViewBuilder
    private func content(geo: GeometryProxy) -> some View {
        let insets = geo.safeAreaInsets
        let pad = EdgeInsets(
            top: insets.top + 12,
            leading: insets.leading + 20,
            bottom: insets.bottom + 12,
            trailing: insets.trailing + 20
        )
        switch player.playerStyle {
        case .studio:
            studioContent(geo: geo, pad: pad)
        case .turntable:
            turntableContent(geo: geo, pad: pad)
        case .standard, .glass:
            if geo.size.width > geo.size.height {
                landscapeContent(geo: geo, pad: pad)
            } else {
                portraitContent(geo: geo, pad: pad)
            }
        }
    }

    /// The lyrics panel in place of the artwork, when the lyrics
    /// toggle is on and a track is playing. Nil otherwise.
    @ViewBuilder
    private func lyricsOrArtwork(geo: GeometryProxy, pad: EdgeInsets, maxWidth: CGFloat, maxHeight: CGFloat) -> some View {
        if showingLyrics, let lyricsStore = player.lyricsStore, player.currentTrack != nil {
            LyricsPanelView(store: lyricsStore, player: player)
                .frame(maxWidth: maxWidth, maxHeight: maxHeight)
        } else {
            artwork(maxWidth: maxWidth, maxHeight: maxHeight)
        }
    }

    private func portraitContent(geo: GeometryProxy, pad: EdgeInsets) -> some View {
        VStack(spacing: 0) {
            topBar
            Spacer(minLength: 8)
            lyricsOrArtwork(
                geo: geo, pad: pad,
                maxWidth: geo.size.width - pad.leading - pad.trailing,
                maxHeight: geo.size.height * 0.45
            )
            videoErrorText
            Spacer(minLength: 12)
            titleBlock(alignment: .center)
            SeekBar(player: player)
                .padding(.top, 18)
            controls(showVideoButton: false)
                .padding(.top, 18)
            statusSourceRow
                .padding(.top, 16)
            stopButton
                .padding(.top, 18)
            Spacer(minLength: 8)
        }
        .padding(pad)
    }

    /// Apple Music landscape: artwork on the left sized from the
    /// HEIGHT, title/scrubber/controls in a column on the right.
    /// The top bar (chevron + more menu) spans the full width.
    private func landscapeContent(geo: GeometryProxy, pad: EdgeInsets) -> some View {
        VStack(spacing: 0) {
            topBar
            HStack(alignment: .center, spacing: 24) {
                VStack(spacing: 0) {
                    lyricsOrArtwork(
                        geo: geo, pad: pad,
                        maxWidth: (geo.size.width - pad.leading - pad.trailing) * 0.44,
                        maxHeight: (geo.size.height - pad.top - pad.bottom) * 0.82
                    )
                    videoErrorText
                }
                VStack(alignment: .leading, spacing: 0) {
                    Spacer(minLength: 0)
                    titleBlock(alignment: .leading)
                    SeekBar(player: player)
                        .padding(.top, 16)
                    controls(showVideoButton: player.showsVideoAction)
                        .padding(.top, 16)
                    statusSourceRow
                        .padding(.top, 14)
                    stopButton
                        .padding(.top, 16)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.top, 12)
        }
        .padding(pad)
    }

    // MARK: - Studio skin (Phase 4)

    /// Yingxia's studio skin: a console layout — big artwork,
    /// transport, then the queue as a tappable list, so the next
    /// tracks are visible without leaving Now Playing. Portrait
    /// only; the Duo's inner landscape still gets the studio
    /// column (the queue scrolls), which fits because nothing
    /// here sizes from a fixed width.
    private func studioContent(geo: GeometryProxy, pad: EdgeInsets) -> some View {
        VStack(spacing: 0) {
            topBar
            lyricsOrArtwork(
                geo: geo, pad: pad,
                maxWidth: geo.size.width - pad.leading - pad.trailing,
                maxHeight: geo.size.height * 0.3
            )
            videoErrorText
            titleBlock(alignment: .center)
                .padding(.top, 12)
            SeekBar(player: player)
                .padding(.top, 14)
            controls(showVideoButton: false)
                .padding(.top, 14)
            statusSourceRow
                .padding(.top, 12)
            queueList
                .padding(.top, 12)
            stopButton
                .padding(.top, 12)
            Spacer(minLength: 8)
        }
        .padding(pad)
    }

    /// The queue in play order (shuffled order when shuffling),
    /// with the current track highlighted. Tapping a row jumps
    /// to it. Hidden for a one-track queue.
    private var queueList: some View {
        Group {
            if let queue = player.queue, queue.tracks.count > 1 {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(queue.order.enumerated()), id: \.offset) { position, trackIndex in
                            let track = queue.tracks[trackIndex]
                            Button {
                                player.playTrack(at: trackIndex)
                            } label: {
                                HStack(spacing: 10) {
                                    Text("\(position + 1)")
                                        .font(.caption)
                                        .foregroundStyle(.white.opacity(0.5))
                                        .frame(width: 24, alignment: .trailing)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(track.title)
                                            .font(.subheadline)
                                            .foregroundStyle(trackIndex == queue.currentIndex ? .white : .white.opacity(0.8))
                                            .lineLimit(1)
                                        if let artist = track.artist {
                                            Text(artist)
                                                .font(.caption)
                                                .foregroundStyle(.white.opacity(0.5))
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    if trackIndex == queue.currentIndex {
                                        Image(systemName: player.isPlaying ? "waveform" : "pause")
                                            .foregroundStyle(.white.opacity(0.8))
                                    }
                                }
                                .padding(.vertical, 6)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Turntable skin (Phase 4)

    /// Yingxia's turntable skin: the cover on a spinning vinyl
    /// disc with a label and spindle hole, transport below. The
    /// disc angle advances on a timer while playing and holds on
    /// pause — a real record does not spin back to zero.
    private func turntableContent(geo: GeometryProxy, pad: EdgeInsets) -> some View {
        VStack(spacing: 0) {
            topBar
            if showingLyrics, let lyricsStore = player.lyricsStore, player.currentTrack != nil {
                LyricsPanelView(store: lyricsStore, player: player)
                    .frame(
                        maxWidth: geo.size.width - pad.leading - pad.trailing,
                        maxHeight: geo.size.height * 0.42
                    )
            } else {
                turntableDisc(maxSize: min(
                    geo.size.width - pad.leading - pad.trailing,
                    geo.size.height * 0.42
                ))
            }
            videoErrorText
            titleBlock(alignment: .center)
                .padding(.top, 16)
            SeekBar(player: player)
                .padding(.top, 18)
            controls(showVideoButton: false)
                .padding(.top, 18)
            statusSourceRow
                .padding(.top, 16)
            stopButton
                .padding(.top, 18)
            Spacer(minLength: 8)
        }
        .padding(pad)
        .onReceive(Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()) { _ in
            if player.isPlaying { discAngle += 1.5 }
        }
    }

    /// A vinyl disc: black with groove rings, the cover as the
    /// label, a spindle hole in the middle. Rotates with the
    /// timer-driven angle.
    private func turntableDisc(maxSize: CGFloat) -> some View {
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
        .shadow(radius: 16)
    }

    @ViewBuilder
    private var videoErrorText: some View {
        if let errorKey = player.videoErrorKey {
            Text(L.string(errorKey))
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.8))
                .multilineTextAlignment(.center)
                .padding(.top, 10)
        }
    }

    // MARK: - Background

    /// The cover, blurred heavily and darkened so white text reads
    /// in light and dark mode. Falls back to a dark neutral
    /// gradient when there is no cover (Spotify embed tracks have
    /// no per-track cover art).
    private var background: some View {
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
            if isGlass {
                Rectangle().fill(.ultraThinMaterial)
            }
            LinearGradient(
                colors: isGlass
                    ? [.black.opacity(0.35), .black.opacity(0.12), .black.opacity(0.45)]
                    : [.black.opacity(0.55), .black.opacity(0.25), .black.opacity(0.65)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
    }

    // MARK: - Top bar

    /// Chevron-down close on the left; Yingxia's "more" menu on
    /// the right: Play Video + Stop. The video.toggle is gone in
    /// 1.0.4 — video is an explicit action, not a mode.
    private var topBar: some View {
        HStack {
            Button {
                player.closeNowPlaying()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.title3)
                    .foregroundStyle(.white)
            }
            Spacer()
            if player.lyricsEnabled {
                Button {
                    showingLyrics.toggle()
                } label: {
                    Image(systemName: showingLyrics ? "text.quote" : "quote.bubble")
                        .font(.title3)
                        .foregroundStyle(.white)
                }
                .accessibilityLabel(L.string("lyrics.title"))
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
                if player.showsVideoAction {
                    Button {
                        player.openVideoPlayer()
                    } label: {
                        Label(L.string("nowplaying.playVideo"), systemImage: "music.note.tv")
                    }
                    .disabled(player.isResolving || player.currentTrack == nil)
                }
                if player.showsMVAction {
                    Button {
                        player.openMusicVideo()
                    } label: {
                        Label(L.string("nowplaying.playMV"), systemImage: "music.note.tv")
                    }
                    .disabled(player.isResolving || player.currentTrack == nil)
                }
                Button(role: .destructive) {
                    player.stop()
                } label: {
                    Label(L.string("player.stop"), systemImage: "xmark")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.title3)
                    .foregroundStyle(.white)
            }
            .accessibilityLabel(L.string("player.more"))
        }
    }

    // MARK: - Artwork

    /// The cover poster, fitted into a box: a square of side
    /// min(maxWidth, maxHeight, whatever the parent offers). The
    /// box is derived from the container, so the artwork can never
    /// overflow it — the 1.0.2 version sized from container.width
    /// with a fixed 360pt chrome allowance, which is wrong in
    /// landscape and under Duo safe-area insets.
    @ViewBuilder
    private func artwork(maxWidth: CGFloat, maxHeight: CGFloat) -> some View {
        ZStack {
            if let cover = player.currentTrack?.coverURL {
                AsyncImage(url: cover) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.secondary.opacity(0.2)
                }
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay {
                    if isGlass {
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(.white.opacity(0.35), lineWidth: 1)
                    }
                }
            } else {
                Image(systemName: "music.note")
                    .font(.largeTitle)
                    .foregroundStyle(.white.opacity(0.7))
                    .background(Color.secondary.opacity(0.2))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: maxWidth, maxHeight: maxHeight)
        .scaleEffect(player.isPlaying ? 1 : 0.93)
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: player.isPlaying)
        .shadow(radius: 12)
    }

    // MARK: - Title

    /// Title + "artist · 3/12" queue line (Yingxia's header row:
    /// title, then artist and queue position joined with " · ").
    private func titleBlock(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 4) {
            Text(player.currentTrack?.title ?? "")
                .font(.title2)
                .fontWeight(.semibold)
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(alignment == .leading ? .leading : .center)
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
                .multilineTextAlignment(alignment == .leading ? .leading : .center)
        }
        .frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : .center)
    }

    private var subtitle: String {
        var parts: [String] = []
        if let artist = player.currentTrack?.artist {
            parts.append(artist)
        } else {
            parts.append(L.string("player.unknownArtist"))
        }
        if let position = player.queuePositionText {
            parts.append(position)
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Status / source row

    /// Yingxia's status/source row: audio quality label on the
    /// left ("HLS" / "itag 140", "resolving" while the track is
    /// still resolving), the "YouTube" credit on the right. One
    /// line when it fits, two lines when it does not.
    private var statusSourceRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                statusText
                Spacer(minLength: 0)
                sourceText
            }
            VStack(alignment: .leading, spacing: 4) {
                statusText
                sourceText
            }
        }
    }

    private var statusText: some View {
        Group {
            if player.isResolving {
                Text(L.string("player.resolving"))
            } else if let label = player.audioSourceLabel {
                Text(label)
            } else {
                Text("")
            }
        }
        .font(.caption.weight(.medium))
        .monospacedDigit()
        .foregroundStyle(.white.opacity(0.7))
        .lineLimit(2)
    }

    /// The source credit on the right: "YouTube" for YouTube /
    /// Spotify tracks (Spotify plays by YouTube matching), the
    /// platform name for sourced tracks (their channel upstream is
    /// already the status label on the left).
    private var sourceText: some View {
        Text(sourceCredit)
            .font(.caption2)
            .foregroundStyle(.white.opacity(0.5))
            .lineLimit(1)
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

    // MARK: - Controls

    /// Playback controls. In the narrow landscape column the row
    /// also carries the Play Video button (Yingxia's
    /// openInVideoPlayer control); in portrait the menu in the top
    /// bar holds it. Tighter spacing and a smaller play button in
    /// landscape so the row can never run off the trailing edge.
    private func controls(showVideoButton: Bool) -> some View {
        HStack(spacing: showVideoButton ? 28 : 36) {
            Button {
                player.toggleShuffle()
            } label: {
                Image(systemName: "shuffle")
                    .foregroundStyle(player.queue?.isShuffling == true ? Color.accentColor : .white.opacity(0.7))
            }
            Button {
                player.previousTrack()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.title2)
                    .foregroundStyle(.white)
            }
            Button {
                player.togglePlayPause()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: showVideoButton ? 48 : 56))
                    .foregroundStyle(.white)
            }
            Button {
                player.nextTrack()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.title2)
                    .foregroundStyle(.white)
            }
            Button {
                player.cycleRepeatMode()
            } label: {
                Image(systemName: repeatIcon)
                    .foregroundStyle(player.queue?.repeatMode == .off ? .white.opacity(0.7) : Color.accentColor)
            }
            if showVideoButton {
                Button {
                    player.openVideoPlayer()
                } label: {
                    Image(systemName: "play.rectangle")
                        .foregroundStyle(.white.opacity(0.7))
                }
                .disabled(player.isResolving || player.currentTrack == nil)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var repeatIcon: String {
        switch player.queue?.repeatMode {
        case .one: return "repeat.1"
        case .all: return "repeat"
        default: return "repeat"
        }
    }

    // MARK: - Stop

    private var stopButton: some View {
        Button {
            player.stop()
        } label: {
            Image(systemName: "xmark")
                .font(.title3)
                .foregroundStyle(.white.opacity(0.7))
        }
    }
}

// MARK: - Seek bar

/// Drag-from-origin seek bar, after Yingxia's MusicScrubber (design
/// studied, code written fresh): a drag moves from where the song
/// is by the finger's travel — a touch away from the thumb does not
/// jump there; only a tap goes to its point. The fill is a rectangle
/// clipped to the track's capsule, not a capsule of its own: a
/// capsule narrower than the bar's height draws as a lens, so the
/// fill's left end would come out pointed. Elapsed on the left,
/// -remaining on the right; VoiceOver adjusts ±10 s.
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
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
                    .monospacedDigit()
                Spacer()
                Text(total > 0 ? "-" + formatTime(total - position) : "--:--")
                    .font(.caption)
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
