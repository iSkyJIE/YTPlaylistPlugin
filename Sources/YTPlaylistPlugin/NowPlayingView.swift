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
                VStack(spacing: 0) {
                    topBar
                    Spacer(minLength: 8)
                    artwork(size: artworkSide(container: geo.size))
                    if let errorKey = player.videoErrorKey {
                        Text(L.string(errorKey))
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.8))
                            .multilineTextAlignment(.center)
                            .padding(.top, 10)
                    }
                    Spacer(minLength: 12)
                    titleBlock
                    scrubber
                        .padding(.top, 18)
                    controls
                        .padding(.top, 18)
                    stopButton
                        .padding(.top, 18)
                    Spacer(minLength: 8)
                }
                .padding(.horizontal, 24)
                .padding(.top, 16)
                .padding(.bottom, 24)
            }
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

    /// Artwork side from the container: as large as fits without
    /// crowding the title, scrubber and controls. Never a fixed
    /// width; the floor keeps tiny containers readable.
    private func artworkSide(container: CGSize) -> CGFloat {
        let chromeHeight: CGFloat = 360  // top bar + title + scrubber + controls + stop + paddings
        return max(160, min(container.width - 48, container.height - chromeHeight))
    }

    @ViewBuilder
    private func artwork(size: CGFloat) -> some View {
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
        .frame(width: size, height: size)
        .scaleEffect(player.isPlaying ? 1 : 0.93)
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: player.isPlaying)
        .shadow(radius: 12)
    }

    // MARK: - Title

    private var titleBlock: some View {
        VStack(spacing: 4) {
            Text(player.currentTrack?.title ?? "")
                .font(.title2)
                .fontWeight(.semibold)
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.center)
            Text(player.currentTrack?.artist ?? L.string("player.unknownArtist"))
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
                .multilineTextAlignment(.center)
        }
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

    private var controls: some View {
        HStack(spacing: 36) {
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
                    .font(.system(size: 56))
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
/// view owns the scrubber and controls. The layer's frame tracks
/// the view's bounds on every SwiftUI update.
struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(layer)
        context.coordinator.layer = layer
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.layer?.player = player
        context.coordinator.layer?.frame = uiView.bounds
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var layer: AVPlayerLayer?
    }
}
