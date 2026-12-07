// MARK: - Full-screen Now Playing (Apple Music style)
//
// The mini player (PlayerBar) expands here. Design, after Tempo
// ("Now Playing screen where the background is an animated blurred
// mesh gradient taken from the album art colors... large album art
// that springs when play/pause is tapped, a scrubber... mini-player
// that sits as a Liquid Glass accessory... expands into Now Playing
// with a matched-geometry animation"), ShoutKit ("A Liquid Glass
// mini-player above the tab bar and a full-screen Now Playing")
// and the Kodeco mini-player -> full-screen transition:
//
//   - Background: the cover image, blurred heavily, under a
//     darkening gradient. White text sits on that darkened artwork
//     in light AND dark mode — this is a media surface, not a
//     document surface, so its look is mode-independent by design;
//     the mini player and the lists stay fully adaptive via system
//     materials.
//   - Artwork area: video plays here when video is on (a bare
//     AVPlayerLayer over the shared AVPlayer — no transport
//     controls, the scrubber and buttons below drive it), cover
//     art otherwise. The artwork springs on play/pause.
//   - Big title/artist, scrubber with elapsed and -remaining,
//     large prev/play/next, shuffle/repeat, stop, chevron-down
//     close.
//   - A matched-geometry transition across the fullScreenCover
//     boundary is unreliable, so the expansion is a simple
//     transition — the cover is the same view in both places, so
//     the visual continuity reads fine without it.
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
    @State private var dragValue: Double?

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
        if geo.size.width > geo.size.height {
            landscapeContent(geo: geo, pad: pad)
        } else {
            portraitContent(geo: geo, pad: pad)
        }
    }

    private func portraitContent(geo: GeometryProxy, pad: EdgeInsets) -> some View {
        VStack(spacing: 0) {
            topBar
            Spacer(minLength: 8)
            artwork(
                maxWidth: geo.size.width - pad.leading - pad.trailing,
                maxHeight: geo.size.height * 0.45
            )
            videoErrorText
            Spacer(minLength: 12)
            titleBlock(alignment: .center)
            scrubber
                .padding(.top, 18)
            controls(compact: false)
                .padding(.top, 18)
            stopButton
                .padding(.top, 18)
            Spacer(minLength: 8)
        }
        .padding(pad)
    }

    /// Apple Music landscape: artwork on the left sized from the
    /// HEIGHT, title/scrubber/controls in a column on the right.
    /// The top bar (chevron + video toggle) spans the full width.
    private func landscapeContent(geo: GeometryProxy, pad: EdgeInsets) -> some View {
        VStack(spacing: 0) {
            topBar
            HStack(alignment: .center, spacing: 24) {
                VStack(spacing: 0) {
                    artwork(
                        maxWidth: (geo.size.width - pad.leading - pad.trailing) * 0.44,
                        maxHeight: (geo.size.height - pad.top - pad.bottom) * 0.82
                    )
                    videoErrorText
                }
                VStack(alignment: .leading, spacing: 0) {
                    Spacer(minLength: 0)
                    titleBlock(alignment: .leading)
                    scrubber
                        .padding(.top, 16)
                    controls(compact: true)
                        .padding(.top, 16)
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
            LinearGradient(
                colors: [.black.opacity(0.55), .black.opacity(0.25), .black.opacity(0.65)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
    }

    // MARK: - Top bar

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
            Button {
                player.setVideoEnabled(!player.videoEnabled)
            } label: {
                Image(systemName: "video.fill")
                    .foregroundStyle(player.videoEnabled ? .white : .white.opacity(0.5))
            }
        }
    }

    // MARK: - Artwork / video

    /// Artwork fitted into a box: a square of side
    /// min(maxWidth, maxHeight, whatever the parent offers). The
    /// box is derived from the container, so the artwork can never
    /// overflow it — the 1.0.2 version sized from container.width
    /// with a fixed 360pt chrome allowance, which is wrong in
    /// landscape and under Duo safe-area insets.
    @ViewBuilder
    private func artwork(maxWidth: CGFloat, maxHeight: CGFloat) -> some View {
        ZStack {
            if player.videoEnabled {
                PlayerLayerView(player: player.player)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            } else if let cover = player.currentTrack?.coverURL {
                AsyncImage(url: cover) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.secondary.opacity(0.2)
                }
                .clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                Image(systemName: "music.note")
                    .font(.largeTitle)
                    .foregroundStyle(.white.opacity(0.7))
                    .background(Color.secondary.opacity(0.2))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            if player.videoLoading {
                ProgressView(L.string("nowplaying.loadingVideo"))
                    .font(.footnote)
                    .foregroundStyle(.white)
                    .padding(12)
                    .background(.black.opacity(0.5))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: maxWidth, maxHeight: maxHeight)
        .scaleEffect(player.isPlaying ? 1 : 0.93)
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: player.isPlaying)
        .shadow(radius: 12)
    }

    // MARK: - Title

    private func titleBlock(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 4) {
            Text(player.currentTrack?.title ?? "")
                .font(.title2)
                .fontWeight(.semibold)
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(alignment == .leading ? .leading : .center)
            Text(player.currentTrack?.artist ?? L.string("player.unknownArtist"))
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
                .multilineTextAlignment(alignment == .leading ? .leading : .center)
        }
        .frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : .center)
    }

    // MARK: - Scrubber

    private var scrubber: some View {
        VStack(spacing: 4) {
            Slider(
                value: Binding(
                    get: { dragValue ?? player.currentTime },
                    set: { dragValue = $0 }
                ),
                in: 0...max(player.duration, 1),
                onEditingChanged: { editing in
                    if !editing, let value = dragValue {
                        player.seek(to: value)
                        dragValue = nil
                    }
                }
            )
            .accentColor(.white)
            HStack {
                Text(formatTime(dragValue ?? player.currentTime))
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
                    .monospacedDigit()
                Spacer()
                Text("-" + formatTime(remainingTime))
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
                    .monospacedDigit()
            }
        }
    }

    private var remainingTime: Double {
        max(player.duration - player.currentTime, 0)
    }

    // MARK: - Controls

    /// Playback controls. Compact in landscape (narrower right
    /// column): tighter spacing and a smaller play button so the
    /// row can never run off the trailing edge.
    private func controls(compact: Bool) -> some View {
        HStack(spacing: compact ? 28 : 36) {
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
                    .font(.system(size: compact ? 48 : 56))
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

    private func formatTime(_ seconds: Double) -> String {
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
}

// MARK: - Bare video layer

/// A bare video layer (no transport controls) for the Now Playing
/// artwork area. It renders the shared AVPlayer; the Now Playing
/// view owns the scrubber and controls.
///
/// The view's backing layer IS the AVPlayerLayer, so UIKit resizes
/// the video layer automatically on every bounds change (rotation,
/// Duo fold/unfold, container resize). 1.0.2 added the layer as a
/// plain sublayer and only set its frame in updateUIView, which
/// SwiftUI does not reliably call on resize — the layer kept a
/// stale (often zero) frame and the video was invisible even
/// though the composition was playing.
struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerVideoView {
        let view = PlayerVideoView()
        view.backgroundColor = .black
        view.playerLayer.player = player
        // Letterbox: the artwork area is square and the video is
        // 16:9 — .resizeAspectFill would crop the sides off.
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
