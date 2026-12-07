import AVFoundation
import Combine
import Foundation
import MediaPlayer
import UIKit

// MARK: - Player view model (AVPlayer)
//
// Owns the AVPlayer and the play queue. Audio URLs are resolved fresh
// here, at play time, from the InnerTube player call — one URL per
// track, held only in memory while that track plays, never written to
// disk (see YTPlaylistCore: the track model has no audio-URL field).
//
// Behaviour on a track that cannot be resolved (deleted / private /
// region-blocked video inside an otherwise public list): skip ahead
// automatically, up to 3 tracks in a row, then stop and show the error
// instead of silently marching through a dead list.

@MainActor
public final class PlayerViewModel: ObservableObject {
    private let client: InnerTubeClient
    private let log: (String) -> Void

    public let player = AVPlayer()

    @Published public private(set) var playlist: SavedPlaylist?
    @Published public private(set) var queue: PlaybackQueue?
    @Published public private(set) var currentTrack: PlaylistTrack?
    @Published public private(set) var isPlaying = false
    @Published public private(set) var isResolving = false
    @Published public private(set) var errorKey: String?
    @Published public private(set) var currentTime: Double = 0
    @Published public private(set) var duration: Double = 0

    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var consecutiveFailures = 0
    private static let maxConsecutiveFailures = 3

    // MARK: - Now Playing (lock screen / Control Center / Dynamic Island)
    //
    // The upstream MusicPlugin drives exactly this surface
    // (AVAudioSessionCategoryPlayback + MPNowPlayingInfoCenter +
    // MPRemoteCommandCenter); 1.0.0 had none of it, so audio kept
    // playing in the background with nothing shown anywhere.
    private var audioSessionConfigured = false
    /// (command, token) pairs from MPRemoteCommand.addTarget(handler:);
    /// the token is per-command, so it must be removed from the same
    /// command that issued it. Removing every target of a shared
    /// command (removeTarget(nil)) would also drop the host's or
    /// another plugin's handlers — never do that.
    /// The token is `Any` because addTarget(handler:) returns `Any`
    /// (an `Any` does not implicitly convert to NSObjectProtocol).
    private var remoteCommandTokens: [(command: MPRemoteCommand, token: Any)] = []
    /// Cover art, in memory only, keyed by videoId. Never persisted:
    /// the track model stores only the cover URL, not image data.
    private var artworkCache: [String: MPMediaItemArtwork] = [:]
    private var lastNowPlayingUpdate = Date.distantPast
    private static let nowPlayingUpdateInterval: TimeInterval = 1.0

    public init(client: InnerTubeClient = InnerTubeClient(), log: @escaping (String) -> Void = { _ in }) {
        self.client = client
        self.log = log
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            guard let self else { return }
            Task { @MainActor in
                self.currentTime = time.seconds.isFinite ? time.seconds : 0
                if let itemDuration = self.player.currentItem?.duration.seconds,
                   itemDuration.isFinite {
                    self.duration = itemDuration
                }
                self.isPlaying = self.player.timeControlStatus == .playing
                // Keep lock screen / Control Center progress fresh,
                // throttled to ~1 s (this observer fires every 0.5 s).
                if Date().timeIntervalSince(self.lastNowPlayingUpdate) >= Self.nowPlayingUpdateInterval {
                    self.updateNowPlaying()
                }
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil, queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            Task { @MainActor in
                guard let item = notification.object as? AVPlayerItem,
                      item == self.player.currentItem else { return }
                await self.handleTrackEnded()
            }
        }
        registerRemoteCommands()
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        for (command, token) in remoteCommandTokens {
            command.removeTarget(token)
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // MARK: - Playback entry points

    /// Start a playlist at a track index.
    public func play(playlist: SavedPlaylist, at index: Int) {
        self.playlist = playlist
        // PlaybackQueue's init already positions at `index`.
        self.queue = PlaybackQueue(tracks: playlist.tracks, startIndex: index)
        Task { await playCurrent() }
    }

    /// Jump to a track inside the current queue.
    public func playTrack(at index: Int) {
        guard var queue else { return }
        guard queue.jump(to: index) != nil else { return }
        self.queue = queue
        Task { await playCurrent() }
    }

    public func togglePlayPause() {
        if player.timeControlStatus == .playing {
            pause()
        } else {
            resume()
        }
    }

    private func pause() {
        player.pause()
        isPlaying = false
        updateNowPlaying()
    }

    private func resume() {
        configureAudioSession()
        if player.currentItem != nil {
            player.play()
            isPlaying = true
        } else {
            Task { await playCurrent() }
        }
        updateNowPlaying()
    }

    public func nextTrack() {
        guard var queue else { return }
        guard queue.next() != nil else {
            // End of the list with repeat off.
            player.pause()
            isPlaying = false
            updateNowPlaying()
            self.queue = queue
            return
        }
        self.queue = queue
        Task { await playCurrent() }
    }

    public func previousTrack() {
        guard var queue else { return }
        // Within the first 3 seconds, "previous" restarts the track.
        if currentTime > 3 {
            seek(to: 0)
            return
        }
        guard queue.previous() != nil else { return }
        self.queue = queue
        Task { await playCurrent() }
    }

    public func toggleShuffle() {
        guard var queue else { return }
        queue.toggleShuffle()
        self.queue = queue
    }

    public func cycleRepeatMode() {
        guard var queue else { return }
        queue.cycleRepeatMode()
        self.queue = queue
    }

    public func seek(to seconds: Double) {
        guard player.currentItem != nil else { return }
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
        currentTime = seconds
        updateNowPlaying()
    }

    public func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        isPlaying = false
        currentTrack = nil
        currentTime = 0
        duration = 0
        clearNowPlaying()
    }

    public func clearError() {
        errorKey = nil
    }

    // MARK: - Internals

    private func playCurrent() async {
        guard let track = queue?.currentTrack else { return }
        configureAudioSession()
        currentTrack = track
        errorKey = nil
        isResolving = true
        defer { isResolving = false }
        do {
            let url = try await client.resolveAudioURL(videoId: track.videoId)
            consecutiveFailures = 0
            let item = AVPlayerItem(url: url)
            player.replaceCurrentItem(with: item)
            currentTime = 0
            duration = track.durationSeconds ?? 0
            player.play()
            isPlaying = true
            updateNowPlaying()
            fetchArtwork(for: track)
            log("Playing \(track.videoId) (itag 140, resolved at play time)")
        } catch let error as PlaylistError {
            consecutiveFailures += 1
            log("Resolve failed for \(track.videoId): \(error.localizedDescription)")
            if consecutiveFailures < Self.maxConsecutiveFailures {
                nextTrack()
            } else {
                consecutiveFailures = 0
                errorKey = error.localizationKey
                player.pause()
                isPlaying = false
                updateNowPlaying()
            }
        } catch {
            errorKey = "playlist.error.unplayable"
            player.pause()
            isPlaying = false
            updateNowPlaying()
        }
    }

    private func handleTrackEnded() async {
        guard var queue else { return }
        if queue.repeatMode == .one {
            seek(to: 0)
            player.play()
            isPlaying = true
            return
        }
        guard queue.next() != nil else {
            player.pause()
            isPlaying = false
            updateNowPlaying()
            self.queue = queue
            return
        }
        self.queue = queue
        await playCurrent()
    }

    // MARK: - Now Playing (MPNowPlayingInfoCenter / MPRemoteCommandCenter)

    /// One-time audio session setup, mirroring the upstream
    /// MusicPlugin: playback category + default mode, activated so the
    /// system treats this as media playback (background audio + Now
    /// Playing surface). A failure only logs — playback itself must
    /// never crash because the session refused.
    private func configureAudioSession() {
        guard !audioSessionConfigured else { return }
        audioSessionConfigured = true
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            log("Audio session configured: playback category")
        } catch {
            log("Audio session setup failed: \(error.localizedDescription)")
        }
    }

    /// Push the current track + position to the lock screen / Control
    /// Center / Dynamic Island. No-ops when nothing is playing.
    private func updateNowPlaying() {
        guard let track = currentTrack else { return }
        var info = nowPlayingInfo(
            for: track,
            albumTitle: playlist?.title,
            elapsedSeconds: currentTime,
            playbackRate: isPlaying ? 1.0 : 0.0
        )
        if let artwork = artworkCache[track.videoId] {
            info[NowPlayingInfoKey.artwork] = artwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        lastNowPlayingUpdate = Date()
    }

    private func clearNowPlaying() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    /// Wire the lock screen / headset / Control Center commands to the
    /// existing playback methods. Registered once in init; the tokens
    /// are removed in deinit (see the stored-property comment — never
    /// removeTarget(nil) on the shared center).
    ///
    /// The handlers use the explicit `addTarget(handler:)` form with
    /// fully typed closures: the trailing-closure form is ambiguous
    /// between MPRemoteCommand's two addTarget overloads (target/action
    /// vs handler) and Swift refuses it with "ambiguous expression,
    /// needs type annotation" (CI Build #11, one error per command).
    /// The handler signature is exactly
    /// `(MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus`; the
    /// change-position command downcasts the event to
    /// MPChangePlaybackPositionCommandEvent, as in Apple's own examples.
    private func registerRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        remoteCommandTokens.append((center.playCommand, center.playCommand.addTarget(handler: { [weak self] (_: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus in
            guard let self else { return .commandFailed }
            Task { @MainActor in self.resume() }
            return .success
        })))
        remoteCommandTokens.append((center.pauseCommand, center.pauseCommand.addTarget(handler: { [weak self] (_: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus in
            guard let self else { return .commandFailed }
            Task { @MainActor in self.pause() }
            return .success
        })))
        remoteCommandTokens.append((center.nextTrackCommand, center.nextTrackCommand.addTarget(handler: { [weak self] (_: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus in
            guard let self else { return .commandFailed }
            Task { @MainActor in self.nextTrack() }
            return .success
        })))
        remoteCommandTokens.append((center.previousTrackCommand, center.previousTrackCommand.addTarget(handler: { [weak self] (_: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus in
            guard let self else { return .commandFailed }
            Task { @MainActor in self.previousTrack() }
            return .success
        })))
        remoteCommandTokens.append((center.changePlaybackPositionCommand, center.changePlaybackPositionCommand.addTarget(handler: { [weak self] (commandEvent: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus in
            guard let self else { return .commandFailed }
            guard let event = commandEvent as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            Task { @MainActor in self.seek(to: position) }
            return .success
        })))
    }

    /// Fetch the track cover for the Now Playing artwork, in memory
    /// only (see `artworkCache`). A failure only logs — playback and
    /// the rest of the Now Playing info are unaffected.
    private func fetchArtwork(for track: PlaylistTrack) {
        if artworkCache[track.videoId] != nil {
            updateNowPlaying()
            return
        }
        guard let url = track.coverURL else { return }
        Task {
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                guard let image = UIImage(data: data) else { return }
                let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                artworkCache[track.videoId] = artwork
                if currentTrack?.videoId == track.videoId {
                    updateNowPlaying()
                }
            } catch {
                log("Artwork fetch failed for \(track.videoId): \(error.localizedDescription)")
            }
        }
    }
}
