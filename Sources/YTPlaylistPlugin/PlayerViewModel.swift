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
    /// Full-screen Now Playing (Apple Music style) presentation.
    /// Public setter: SwiftUI's fullScreenCover binding writes it
    /// on interactive dismiss (the view then calls
    /// `nowPlayingDismissed()` for cleanup).
    @Published public var nowPlayingPresented = false
    /// Video in the Now Playing artwork area (itag 134 + itag 140
    /// composition). Off by default; audio keeps playing either way.
    @Published public private(set) var videoEnabled = false
    @Published public private(set) var videoLoading = false
    @Published public private(set) var videoErrorKey: String?
    /// The user wants video while Now Playing is open (set when it
    /// opens, cleared when video is toggled off or playback stops).
    /// A track change drops the old composition; playCurrent()
    /// re-enables for the new track when this is still set.
    private var videoWanted = false

    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var consecutiveFailures = 0
    private static let maxConsecutiveFailures = 3

    /// The media resolved for the current track (audio source, video
    /// URL, true length), in memory only — never persisted.
    private var resolvedMedia: ResolvedMedia?
    /// Known true length of the current track
    /// (`videoDetails.lengthSeconds`, else the listing duration).
    /// The display trusts this over the item clock (see
    /// PlaybackTimeline): the progressive itag-140 fallback can
    /// report ~2x the real duration with silence in the second half.
    private var trustedDuration: Double?
    /// Guard so the synthesized end-of-track fires once per track.
    private var hasSynthesizedEnd = false
    /// Spotify tracks resolved to YouTube videoIds, in memory for
    /// the session only (track id -> YouTube videoId).
    private var resolvedVideoIDs: [String: String] = [:]
    /// The track currently playing after it was removed upstream by
    /// a background sync: it plays to its end, then the player
    /// continues with the fresh queue.
    private var detachedTrack: PlaylistTrack?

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
                // Display trusts the known true duration, not the item
                // clock: the progressive itag-140 fallback reports
                // ~2x the real length with silence in the second half
                // (see PlaybackTimeline). Reaching the true length
                // counts as the natural end, so auto-next fires on
                // time instead of waiting out the silent pad.
                let reconciled = reconciledPlayback(
                    itemCurrentTime: time.seconds,
                    itemDuration: self.player.currentItem?.duration.seconds,
                    trustedDuration: self.trustedDuration
                )
                self.currentTime = reconciled.displayTime
                self.duration = reconciled.displayDuration
                self.isPlaying = self.player.timeControlStatus == .playing
                if reconciled.hasEnded, !self.hasSynthesizedEnd, self.currentTrack != nil {
                    self.hasSynthesizedEnd = true
                    await self.handleTrackEnded()
                }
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
        detachedTrack = nil
        // PlaybackQueue's init already positions at `index`.
        self.queue = PlaybackQueue(tracks: playlist.tracks, startIndex: index)
        Task { await playCurrent() }
    }

    /// Jump to a track inside the current queue.
    public func playTrack(at index: Int) {
        guard var queue else { return }
        guard queue.jump(to: index) != nil else { return }
        detachedTrack = nil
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
        // Detached track (removed upstream by a background sync):
        // finish it, then continue with the fresh queue from its start.
        if detachedTrack != nil {
            detachedTrack = nil
            Task { await playCurrent() }
            return
        }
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
        // Detached track: "previous" just restarts it.
        if detachedTrack != nil {
            seek(to: 0)
            return
        }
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
        videoEnabled = false
        videoLoading = false
        videoErrorKey = nil
        videoWanted = false
        nowPlayingPresented = false
        detachedTrack = nil
        resolvedMedia = nil
        trustedDuration = nil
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
        hasSynthesizedEnd = false
        // A new track means a video composition (if any) belongs to
        // the old track: drop back to audio-only for the new one.
        // Now Playing itself stays open.
        if videoEnabled { videoEnabled = false }
        defer { isResolving = false }
        do {
            let videoId = try await youTubeVideoID(for: track)
            let media = try await client.resolveMedia(videoId: videoId)
            consecutiveFailures = 0
            resolvedMedia = media
            trustedDuration = media.trueDurationSeconds ?? track.durationSeconds
            let item = AVPlayerItem(url: media.audio.url)
            player.replaceCurrentItem(with: item)
            currentTime = 0
            duration = trustedDuration ?? 0
            player.play()
            isPlaying = true
            updateNowPlaying()
            fetchArtwork(for: track)
            // Now Playing is open and video is wanted: the new
            // track needs a fresh composition for its own URLs.
            if nowPlayingPresented && videoWanted {
                await enableVideo()
            }
            log("Playing \(track.videoId) -> \(videoId) (\(media.audio.label), resolved at play time)")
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

    /// The YouTube videoId to play for a track. YouTube tracks carry
    /// their own; Spotify tracks are matched by InnerTube search
    /// ("<title> <artist>", first video result), cached in memory
    /// for the session so a track is only searched once. A failed
    /// search or no match throws `.noAudioFormat`, so the caller
    /// skips the track under the existing skip rule.
    private func youTubeVideoID(for track: PlaylistTrack) async throws -> String {
        guard track.effectiveSource == .spotify else { return track.videoId }
        if let cached = resolvedVideoIDs[track.videoId] { return cached }
        let query = [track.title, track.artist].compactMap { $0 }.joined(separator: " ")
        guard let found = try await client.searchVideo(query: query) else {
            throw PlaylistError.noAudioFormat
        }
        resolvedVideoIDs[track.videoId] = found
        return found
    }

    /// Background sync replaced the track list of the playlist
    /// currently playing. The current track keeps playing (matched
    /// by videoId); if it was removed upstream it plays to its end
    /// detached, then the player continues with the fresh queue.
    /// No-ops when another playlist (or nothing) is playing.
    public func syncQueue(playlistId: String, tracks: [PlaylistTrack]) {
        guard self.playlist?.playlistId == playlistId else { return }
        guard var queue else { return }
        let stillPresent = queue.replaceTracks(tracks)
        self.queue = queue
        if stillPresent {
            detachedTrack = nil
        } else if let current = currentTrack {
            detachedTrack = current
        }
    }

    private func handleTrackEnded() async {
        // Detached track (removed upstream): continue with the fresh
        // queue from its start.
        if detachedTrack != nil {
            detachedTrack = nil
            await playCurrent()
            return
        }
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
        // The lock screen duration is the trusted length: when the
        // listing has none (live video, or a Spotify track before its
        // match resolves), use the resolved video's true length.
        let infoTrack: PlaylistTrack
        if track.durationSeconds == nil, let trusted = trustedDuration {
            infoTrack = PlaylistTrack(
                videoId: track.videoId, title: track.title, artist: track.artist,
                durationSeconds: trusted, coverURLString: track.coverURLString, source: track.source)
        } else {
            infoTrack = track
        }
        var info = nowPlayingInfo(
            for: infoTrack,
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

    // MARK: - Now Playing presentation + video

    /// Open the full-screen Now Playing view. Video turns on with
    /// it: tapping the player to expand means "show me the video"
    /// (1.0.2 left video off by default and nothing ever turned it
    /// on, so the artwork area stayed a still cover). The video
    /// toggle in the top bar still turns it off.
    public func openNowPlaying() {
        nowPlayingPresented = true
        videoWanted = true
        setVideoEnabled(true)
    }

    /// Close it from the chevron button. Video (if on) goes back to
    /// audio-only at the current position; playback continues.
    public func closeNowPlaying() {
        if videoEnabled { disableVideo() }
        nowPlayingPresented = false
    }

    /// Called when Now Playing dismisses any other way (interactive
    /// swipe-down). Same cleanup as the chevron button.
    public func nowPlayingDismissed() {
        if videoEnabled { disableVideo() }
    }

    /// Turn the video in the Now Playing artwork area on or off.
    public func setVideoEnabled(_ enabled: Bool) {
        if enabled {
            Task { await enableVideo() }
        } else {
            disableVideo()
        }
    }

    /// Build the video item (itag 134 video + itag 140 audio in one
    /// composition) and swap to it at the current position. A failure
    /// only marks the video unavailable — the audio keeps playing.
    private func enableVideo() async {
        guard !videoEnabled, let track = currentTrack else { return }
        // Not resolved yet (opened while the track is still
        // resolving): stay silent — playCurrent() re-enables once
        // the media is in. Only a resolved track with no video
        // formats at all reports unavailable.
        guard let media = resolvedMedia else { return }
        guard let videoURL = media.videoURL,
              let audioURL = media.progressiveAudioURL else {
            videoErrorKey = "nowplaying.videoUnavailable"
            return
        }
        videoLoading = true
        videoErrorKey = nil
        defer { videoLoading = false }
        do {
            let item = try await buildVideoItem(videoURL: videoURL, audioURL: audioURL)
            // The user may have closed Now Playing, or toggled
            // video off, while the composition was building: do
            // not swap a video item in behind their back.
            guard nowPlayingPresented, videoWanted else { return }
            let position = currentTime
            player.replaceCurrentItem(with: item)
            hasSynthesizedEnd = false
            if position > 0 {
                await player.seek(to: CMTime(seconds: position, preferredTimescale: 600))
            }
            player.play()
            isPlaying = true
            videoEnabled = true
            updateNowPlaying()
        } catch {
            log("Video composition failed for \(track.videoId): \(error.localizedDescription)")
            videoErrorKey = "nowplaying.videoUnavailable"
        }
    }

    private func disableVideo() {
        // Clear the want first: the toggle can fire while a
        // composition is still building (videoEnabled is still
        // false), and the pending enableVideo must not switch
        // video back on after the user just turned it off.
        videoWanted = false
        guard videoEnabled else { return }
        videoEnabled = false
        swapToAudioOnly()
    }

    /// Swap back to the audio-only item at the current position
    /// (used when video turns off and when Now Playing dismisses).
    /// Background audio keeps working: the item is the same HLS /
    /// progressive audio the player had before the video.
    private func swapToAudioOnly() {
        guard let media = resolvedMedia else { return }
        let position = currentTime
        let item = AVPlayerItem(url: media.audio.url)
        player.replaceCurrentItem(with: item)
        hasSynthesizedEnd = false
        if position > 0 {
            player.seek(to: CMTime(seconds: position, preferredTimescale: 600))
        }
        if isPlaying { player.play() }
        updateNowPlaying()
    }

    /// One composition from the video-only and audio-only files:
    /// duration = min(video, audio), capped at the trusted length
    /// (both files can misreport their duration — the same empty
    /// `stts` quirk as the audio fallback — so the trusted length
    /// is the cap, never the asset's own duration). Inserted at
    /// zero, so the composition timeline IS the true timeline and
    /// seeking stays 1:1.
    private func buildVideoItem(videoURL: URL, audioURL: URL) async throws -> AVPlayerItem {
        let videoAsset = AVURLAsset(url: videoURL)
        let audioAsset = AVURLAsset(url: audioURL)
        let videoDuration = try await videoAsset.load(.duration)
        let audioDuration = try await audioAsset.load(.duration)
        var length = min(videoDuration.seconds, audioDuration.seconds)
        if let trusted = trustedDuration { length = min(length, trusted) }
        guard length.isFinite, length > 0 else {
            throw PlaylistError.playability("video composition: bad duration")
        }
        let range = CMTimeRange(start: .zero, duration: CMTime(seconds: length, preferredTimescale: 600))
        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid),
              let videoAssetTrack = try await videoAsset.loadTracks(withMediaType: .video).first,
              let audioAssetTrack = try await audioAsset.loadTracks(withMediaType: .audio).first else {
            throw PlaylistError.playability("video composition: missing track")
        }
        try videoTrack.insertTimeRange(range, of: videoAssetTrack, at: .zero)
        try audioTrack.insertTimeRange(range, of: audioAssetTrack, at: .zero)
        return AVPlayerItem(asset: composition)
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
