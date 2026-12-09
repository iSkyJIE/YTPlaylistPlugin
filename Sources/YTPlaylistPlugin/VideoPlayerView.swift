// MARK: - Full-screen video player
//
// Opens from Now Playing's "Play Video" action with ONE URL — the
// track's HLS master, which carries H.264 video variants plus AAC
// audio, so AVPlayer plays it directly with adaptive quality
// (verified live 2026-12-07; see VERIFICATION.md §12). The player
// is the shared AVPlayer: opening swaps in the master item at the
// current audio position, closing (Done) swaps back to the
// audio-only item at the same position and keeps playing.
//
// Chrome follows Yingxia's MobilePlayer/PlayerView approach (design
// studied, code written fresh): a Done button, a drag-from-origin
// scrubber, and play/pause — no system AVPlayerViewController, so
// the look stays ours and the close path stays in PlayerViewModel.
// The chrome auto-hides a few seconds into playback; a tap on the
// video brings it back. Picture-in-picture is NOT included: in
// Yingxia it needs an AVPictureInPictureController delegate, a
// setting, and background-mode interplay — not trivial here, and
// the audio already keeps playing in the background through the
// playback audio session.

import SwiftUI
import AVFoundation

struct VideoPlayerView: View {
    @ObservedObject var player: PlayerViewModel
    /// Chrome (Done / title / scrubber / controls) visibility.
    /// Visible on open and while paused; auto-hides while playing.
    @State private var chromeVisible = true
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()
                // The video itself: tap toggles the chrome. The
                // gesture lives on the video layer only, so taps on
                // the chrome buttons do not toggle it.
                PlayerLayerView(player: player.player)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        chromeVisible.toggle()
                        scheduleHideIfPlaying()
                    }
                if chromeVisible {
                    VStack(spacing: 0) {
                        topBar(insets: geo.safeAreaInsets)
                        Spacer()
                        bottomBar(insets: geo.safeAreaInsets)
                    }
                }
            }
        }
        .onAppear { scheduleHideIfPlaying() }
        .onChange(of: player.isPlaying) { playing in
            if playing { scheduleHideIfPlaying() } else { showChrome() }
        }
        .onDisappear { hideTask?.cancel() }
    }

    // MARK: - Chrome

    private func topBar(insets: EdgeInsets) -> some View {
        HStack {
            Button {
                player.closeVideoPlayer()
            } label: {
                Text(L.string("videoplayer.done"))
                    .font(.headline)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.white.opacity(0.15))
                    .clipShape(Capsule())
            }
            Spacer()
            Text(player.currentTrack?.title ?? "")
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundStyle(.white)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
            Spacer()
            // Balances the Done button so the title stays centred.
            Color.clear.frame(width: 76, height: 1)
        }
        .padding(.top, insets.top + 8)
        .padding(.horizontal, 16)
    }

    private func bottomBar(insets: EdgeInsets) -> some View {
        VStack(spacing: 12) {
            SeekBar(player: player)
            // Yingxia's `centerRow` (`MobilePlayer.swift:1539-1560`):
            // play in a 68pt glass circle, prev/next in 52pt glass
            // circles, glyphs 0.4x semibold, 20pt apart.
            HStack(spacing: 20) {
                circleButton("backward.fill", size: 52, label: L.string("player.previous")) {
                    player.previousTrack()
                }
                Button {
                    player.togglePlayPause()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 68 * 0.4, weight: .semibold))
                        .foregroundStyle(.white)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 68, height: 68)
                        .glassSurface(.regular.interactive(), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L.string(player.isPlaying ? "player.pause" : "player.play"))
                circleButton("forward.fill", size: 52, label: L.string("player.next")) {
                    player.nextTrack()
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, insets.bottom + 16)
    }

    private func circleButton(_ symbol: String, size: CGFloat, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.4, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .glassSurface(.regular.interactive(), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: - Auto-hide

    private func showChrome() {
        hideTask?.cancel()
        chromeVisible = true
    }

    /// Hide the chrome a few seconds from now, but only while the
    /// video is actually playing — when paused the controls stay
    /// put. Any tap or state change re-arms the timer.
    private func scheduleHideIfPlaying() {
        hideTask?.cancel()
        guard player.isPlaying else { return }
        hideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            chromeVisible = false
        }
    }
}
