import AVFoundation
import Combine
import Foundation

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
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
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
            player.pause()
            isPlaying = false
        } else if player.currentItem != nil {
            player.play()
            isPlaying = true
        } else {
            Task { await playCurrent() }
        }
    }

    public func nextTrack() {
        guard var queue else { return }
        guard queue.next() != nil else {
            // End of the list with repeat off.
            player.pause()
            isPlaying = false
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
    }

    public func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        isPlaying = false
        currentTrack = nil
        currentTime = 0
        duration = 0
    }

    public func clearError() {
        errorKey = nil
    }

    // MARK: - Internals

    private func playCurrent() async {
        guard let track = queue?.currentTrack else { return }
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
            }
        } catch {
            errorKey = "playlist.error.unplayable"
            player.pause()
            isPlaying = false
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
            self.queue = queue
            return
        }
        self.queue = queue
        await playCurrent()
    }
}
