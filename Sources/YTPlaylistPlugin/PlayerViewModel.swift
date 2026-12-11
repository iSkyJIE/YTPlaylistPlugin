import AVFoundation
import Combine
import Foundation
import GnoixPluginKit
import MediaPlayer
import SwiftUI
import UIKit

// MARK: - Player view model (AVPlayer)
//
// Owns the AVPlayer and the play queue. Audio URLs are resolved fresh
// here, at play time, from the InnerTube player call — one URL per
// track, held only in memory while that track plays, never written to
// disk (see AlohaCore: the track model has no audio-URL field).
//
// Behaviour on a track that cannot be resolved (deleted / private /
// region-blocked video inside an otherwise public list): skip ahead
// automatically, up to 3 tracks in a row, then stop and show the error
// instead of silently marching through a dead list.
//
// Two playback paths (see `playCurrent`): YouTube / Spotify tracks
// resolve through InnerTube as before; sourced tracks (QQ / NetEase /
// Kuwo / Migu, from search or a saved sourced playlist) resolve
// through the music-source channel chain at play time
// (`SourceResolver`), with the channel's upstream shown as the audio
// source label. The chain is the subscription channels first, then
// the user's imported LX sources as the fallback (Phase 2).
// Sourced tracks have no video: `showsVideoAction` is
// false for them and the video player never opens.

/// Holds the observation tokens the player registers (the
/// periodic time observer, the play-to-end + interruption
/// notification observers, the remote-command targets) plus the
/// AVPlayer they belong to. A plain non-actor class on purpose:
/// `deinit` is a nonisolated context in Swift 6, so
/// `PlayerViewModel.deinit` cannot touch the view model's own
/// `@MainActor`-isolated properties — but this holder's own
/// `deinit` runs when the view model releases it during
/// teardown, and can invalidate everything it holds. The
/// cleanup is identical to the old `deinit` body: remove the
/// time observer, both notification observers and every
/// remote-command target, and clear the Now Playing info.
/// The holder is only ever touched from `@MainActor` code (the
/// view model's init / setup / remote-command registration);
/// the weak player reference is nil-safe if the player is
/// released first — then its observers die with it anyway.
private final class PlayerObservationTokens {
    weak var player: AVPlayer?
    var timeObserver: Any?
    var endObserver: NSObjectProtocol?
    /// Item-failure observer (1.0.85): AVPlayer posts
    /// `AVPlayerItemFailedToPlayToEndTime` when the current item
    /// cannot be played (its status became .failed) — the only
    /// signal a resolved-but-dead stream leaves behind. Without
    /// it a dead item sits on screen with `isPlaying == true`
    /// and a frozen progress bar, and nothing ever fails the
    /// track.
    var itemFailedObserver: NSObjectProtocol?
    /// Audio-session interruption observer (1.0.12): re-activate
    /// the session when an interruption ends, so the status bar
    /// does not stay empty after a call.
    var interruptionObserver: NSObjectProtocol?
    /// Background / foreground observers for downloads (1.0.80):
    /// backgrounding starts (or keeps) the background task so
    /// transfers keep going; foregrounding wakes the queue so
    /// anything suspended resumes from its breakpoint.
    var backgroundObserver: NSObjectProtocol?
    var foregroundObserver: NSObjectProtocol?
    /// (command, token) pairs from MPRemoteCommand.addTarget(handler:);
    /// the token is per-command, so it must be removed from the same
    /// command that issued it. Removing every target of a shared
    /// command (removeTarget(nil)) would also drop the host's or
    /// another plugin's handlers — never do that.
    /// The token is `Any` because addTarget(handler:) returns `Any`
    /// (an `Any` does not implicitly convert to NSObjectProtocol).
    var remoteCommandTokens: [(command: MPRemoteCommand, token: Any)] = []

    deinit {
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let itemFailedObserver { NotificationCenter.default.removeObserver(itemFailedObserver) }
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        if let backgroundObserver { NotificationCenter.default.removeObserver(backgroundObserver) }
        if let foregroundObserver { NotificationCenter.default.removeObserver(foregroundObserver) }
        for (command, token) in remoteCommandTokens {
            command.removeTarget(token)
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}

/// Holds the app alive in the background while a song is
/// found or loaded (1.0.104, wave 2, G16): without it, iOS
/// may suspend the app mid-resolve and the song never starts.
/// Yingxia `BackgroundGrace`
/// (`App/MusicPlaybackSession.swift:1846-1866`): held while
/// resolving/loading, released once the song plays, pauses,
/// stops or fails.
@MainActor private final class BackgroundGrace {
    private let name: String
    private var task: UIBackgroundTaskIdentifier = .invalid
    init(name: String) { self.name = name }
    func hold() {
        guard task == .invalid else { return }
        task = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.release() }
        }
    }
    func release() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}

@MainActor @Observable
public final class PlayerViewModel {
    private let client: InnerTubeClient
    private let settingsStore: PluginSettingsStore?
    /// The theme's highlight and failure amber for the player
    /// views (1.0.35): they observe this view model, not the
    /// settings store, so the colours are read through here.
    /// Classic takes its palette accent, as everywhere (1.0.125).
    /// (1.0.45) Read from the tracked `themeSettings` below,
    /// not from the settings store directly: the store is an
    /// `ObservableObject`, and Observation does not track
    /// reads through it — a theme pick would stop redrawing
    /// the player views.
    var themeAccent: Color { themeSettings.themeAccent }
    var themeAmber: Color { themeSettings.themeAmber }
    /// The whole theme settings, for the pages that observe this
    /// view model instead of the home view model (the downloads
    /// page paints its canvas from it). (1.0.45) A tracked
    /// STORED property, not a computed read of the settings
    /// store: the store is an `ObservableObject`, so a computed
    /// read of it registers no Observation tracking and a theme
    /// pick would redraw the picker page only. The settings
    /// sink in `init` keeps this in step with the store.
    var themeSettings: PluginSettings = PluginSettings()
    /// Colour-theme forwarding (1.0.35): same reason as the home
    /// view model — the player views observe this view model, so
    /// a theme pick must redraw them (standard page seek fill,
    /// failure amber) instead of only the picker page.
    private var cancellables = Set<AnyCancellable>()
    private let subscription: CloudMusicSubscription?
    /// Imported LX sources (Phase 2): their providers are appended
    /// after the subscription channels in the resolver, as the
    /// fallback. Nil when the module was created without them.
    private let lxSources: LXSourceLibraryStore?
    /// Liked songs (Phase 3): the same store the home view model
    /// owns, so Now Playing can like the current track and the
    /// Favorites page sees it. Nil when the module was created
    /// without it (older call sites).
    private let favoritesStore: FavoritesStore?
    /// Imported extensions (Phase 4): their providers are appended
    /// after the LX sources in the resolver, as the last fallback.
    /// Nil when the module was created without them.
    private let extSources: ExtLibraryStore?
    /// Playback history + resume points (Phase 4): the same store
    /// the home view model owns, so the home page can show recent
    /// plays. Nil when the module was created without it.
    private let historyStore: PlaybackHistoryStore?
    /// Source health (Phase 4): the resolver records each
    /// channel's outcome here (see SourceResolver). Nil when the
    /// module was created without it.
    private let healthStore: SourceHealthStore?
    /// Lyrics (Phase 4): loaded for each track as it starts, so
    /// the Now Playing panel just displays. Nil when the module
    /// was created without it (then the lyrics toggle is hidden).
    /// Internal: LyricsStore is a plugin-internal type, and every
    /// reader (Now Playing panel) is in this module.
    let lyricsStore: LyricsStore?
    /// Downloads library (1.0.9): where `download(track:)` stores
    /// finished files. Nil when the module was created without one
    /// — download / local playback then report "not ready".
    /// Internal: DownloadsStore is a plugin-internal type.
    let downloadsStore: DownloadsStore?
    /// The pending-download queue (1.0.76): where `download(track:)`
    /// enqueues a song instead of downloading it one-shot. Nil
    /// when there is no downloads store. The view reads its
    /// `pending` list for the "Caching" section. A `var` (not a
    /// `let`) so the queue can be created at the end of init: its
    /// closures capture self, which a `let` assigned in the same
    /// statement could not do.
    public private(set) var downloadQueue: DownloadQueue? = nil
    /// Background task keeping downloads going after the app
    /// backgrounds (1.0.80) — Yingxia `onStart`
    /// (`MusicDownloads.swift:64-65`). `.invalid` when no task is
    /// active. Private: only the background-task helpers touch it.
    private var downloadBackgroundTask: UIBackgroundTaskIdentifier = .invalid
    /// Called after the player records a history entry, so the
    /// home view model can reload its published recent list. Set
    /// by the view model that owns the player.
    @ObservationIgnored public var onHistoryChanged: (() -> Void)?
    /// Navigation hooks the home view model may set (1.0.9): Now
    /// Playing's "more" menu shows "View Artist" / "View Album" /
    /// "Add to Playlist" only when the corresponding hook is set —
    /// the player itself owns no navigation.
    /// The artist name to open (1.0.114): the menu lists each
    /// artist of a multi-artist song separately (Yingxia
    /// `MusicArtistMenu`, `App/MusicView.swift:722-748`), so the
    /// hook carries the chosen name, not the whole track.
    @ObservationIgnored public var onViewArtist: ((String) -> Void)?
    @ObservationIgnored public var onViewAlbum: ((PlaylistTrack) -> Void)?
    /// The style actually shown this presentation: the settings
    /// style. All four styles are free (1.0.10: the Yingxia Pro
    /// trial is removed — this plugin has no Pro membership, so
    /// the 3-try limit only locked the user out with no way to pay).
    public private(set) var presentedStyle: PlayerStyle = .standard
    /// Sleep timer countdown in seconds (1.0.9); nil = no timer.
    /// Hits zero → `stop()` and back to nil.
    public private(set) var sleepTimerRemaining: Int?
    /// "End of Song" sleep mode (1.0.42): instead of a countdown,
    /// stop after the current song finishes, with the next song
    /// cued at its start (Yingxia `SleepTimer.endsWithItem`,
    /// `SleepTimer.swift:22-23, 128-175`). Mutually exclusive
    /// with `sleepTimerRemaining`.
    public private(set) var sleepEndsWithItem = false
    /// The minutes picked for the running countdown (1.0.114),
    /// so the menu ticks the choice that was made while it runs
    /// (Yingxia `SleepTimer.minutes`, `App/SleepTimer.swift:31-32`);
    /// nil when no countdown is armed. The remaining seconds
    /// alone cannot say which choice it was once some have run.
    public private(set) var sleepTimerMinutes: Int?
    /// When the running countdown stops playback (1.0.114), for
    /// the menu's "Until …" subtitle (Yingxia
    /// `SleepTimer.status`, `App/SleepTimer.swift:102-108`): a
    /// fixed moment, so the menu label does not re-render every
    /// second the way reading `sleepTimerRemaining` would.
    public private(set) var sleepTimerDeadline: Date?
    /// A download is in progress (1.0.9).
    public private(set) var isDownloading = false
    private var sleepTimerTask: Task<Void, Never>?
    /// The next song's channel, found while this one ends
    /// (1.0.104, wave 2, G13): the next track starts without a
    /// resolve pause. Yingxia `MusicPreparedSelection`
    /// (`MusicResolution.swift:245-274`): prepared once per
    /// next song, consumed once by `playCurrent`, dropped on
    /// playlist change / stop.
    private var prepared: MusicPreparedSelection?
    /// The track `prepared` was found for; preparation runs
    /// once per next song.
    private var preparedFor: String?
    private var prepareTask: Task<Void, Never>?
    /// The next own song's stream, found while this one ends
    /// (1.0.106): Yingxia prepares an own song's selection too
    /// (`MusicPlaybackSession.prepareNextIfDue`,
    /// `App/MusicPlaybackSession.swift:759-763`), so a crossfade
    /// can reach it; Aloha's prepared selection carries only a
    /// channel source or YouTube media, so the own stream rides
    /// beside it, for `preparedFor`'s track.
    private var preparedOwnStream: ResolvedSourceStream?
    /// Sound (1.0.106): the equalizer / effects / levelling /
    /// crossfade controller (Yingxia `MusicPlaybackSession.sound`,
    /// `App/MusicPlaybackSession.swift:216`). Shared, as Yingxia's
    /// is: the settings page and Now Playing's menu read the same
    /// one the player pushes songs through.
    @ObservationIgnored let sound = MusicSoundController.shared
    /// The crossfade's fading-out song on its old player, its
    /// tap, and the task that lets it go (Yingxia
    /// `MusicPlaybackSession.tail` / `tailTap` / `tailEnd`,
    /// `App/MusicPlaybackSession.swift:218-220`).
    private var tail: AVPlayer?
    private var tailTap: MusicAudioTap?
    private var tailEnd: Task<Void, Never>?
    /// The next song set on its own player for a crossfade
    /// (Yingxia `MusicPlaybackSession.incoming`, `:222`).
    private var incoming: MusicCrossfadeHandoff?
    /// Set by `crossfadeIfDue` as it advances: the load it starts
    /// takes the incoming song over instead of dropping it (every
    /// other load drops it in `stageCurrentTrack`).
    private var crossfadeHandoffPending = false
    /// The MV's media while a music video plays (Phase 4), and
    /// the audio item to swap back to when it closes.
    private var mvMedia: ResolvedMedia?
    private var audioItemBeforeVideo: AVPlayerItem?
    /// The current track's music video, once the lookup has
    /// found one (1.0.114): Now Playing's menu shows Play MV
    /// only then (Yingxia `MusicVideoLookup` +
    /// `MusicVideoButton`, `App/MusicVideoViews.swift:25-51`;
    /// the item is `if let video` in the menu,
    /// `App/MusicNowPlayingScreen.swift:309`). The track id is
    /// the observable half the menu reads; the media rides
    /// beside it so tapping opens the found video at once.
    public private(set) var foundMusicVideoTrackId: String?
    private var foundMusicVideoMedia: ResolvedMedia?
    /// Whether the current track is liked (for Now Playing's more
    /// menu). Refreshed on track change and after a toggle.
    public private(set) var isCurrentTrackLiked = false
    /// The zoom namespace for Now Playing (Yingxia `nowPlayingZoom`, `App/RootView.swift:82` +
    /// `App/MusicNowPlayingScreen.swift:621`): the strip and the presenter live in separate host mount points
    /// with no shared Aloha ancestor, so the ID travels through the shared view model instead of the
    /// environment. Set by the strip on appear; observed, so the strip and the presenter pick it up.
    public var zoomNamespace: Namespace.ID?
    /// Called when the current track actually changes (see
    /// `currentTrack` above), so the home view model can
    /// redraw the continue card. Set by the view model that
    /// owns the player.
    @ObservationIgnored public var onCurrentTrackChanged: (() -> Void)?
    /// Called after the player toggles a like itself (Now Playing's
    /// menu), so the home view model can reload its published
    /// favorites list. Set by the view model that owns the player.
    @ObservationIgnored public var onFavoritesChanged: (() -> Void)?
    private let log: (String) -> Void

    public var player = AVPlayer()

    public private(set) var playlist: SavedPlaylist?
    public private(set) var queue: PlaybackQueue?
    /// The album or playlist the CURRENT track is playing from
    /// (Yingxia `MusicQueue.collection`, `MusicQueue.swift:11`),
    /// set when a track starts and read by
    /// `recordHistoryPosition`: a track of a collection is not
    /// recorded on its own — the collection is recorded instead.
    /// It follows `currentTrack`, not `queue`: `recordHistoryPosition`
    /// runs for the outgoing track before the new queue is in place,
    /// so it must read the collection the outgoing track played
    /// from, not the new queue's.
    private var currentCollection: MusicCollection?
    /// The saved list the current track plays from, if any — the
    /// saved-list half of `currentCollection` (1.0.54, Task H).
    /// Read by the history-position guard for the same reason.
    private var currentSavedPlaylist: SavedPlaylist?
    /// (1.0.45) `didSet` notifies the home view model when
    /// the track actually changes, so the continue card can
    /// hide while playing without the old Combine bridge
    /// (`player.$currentTrack`, gone with `@Published`):
    /// the home view model sets `onCurrentTrackChanged`
    /// like `onFavoritesChanged` below. The videoId guard
    /// keeps a same-track re-set from firing it.
    public private(set) var currentTrack: PlaylistTrack? {
        didSet {
            if oldValue?.videoId != currentTrack?.videoId {
                onCurrentTrackChanged?()
            }
        }
    }
    public private(set) var isPlaying = false
    public private(set) var isResolving = false
    public private(set) var errorKey: String?
    /// A short notice shown in Now Playing's status row (Yingxia
    /// `MusicPlaybackSession.notice`,
    /// `MusicPlaybackSession.swift:49`): a refusal or a wait,
    /// cleared after 3 s by `flash(_:)`.
    public private(set) var notice: String?
    /// Whether a per-song quality switch is in flight (Yingxia
    /// `MusicPlaybackSession.changingQuality`): the More menu
    /// shows an hourglass on the Quality row while it lasts.
    public private(set) var changingQuality = false
    public private(set) var currentTime: Double = 0
    public private(set) var duration: Double = 0
    /// Full-screen Now Playing (Apple Music style) presentation.
    /// Public setter: SwiftUI's fullScreenCover binding writes it
    /// on interactive dismiss.
    public var nowPlayingPresented = false
    /// Full-screen video player presentation. The video player plays
    /// one URL — the track's HLS master, which carries H.264 video
    /// variants plus AAC audio — on the shared AVPlayer, then swaps
    /// back to the audio-only item when it closes.
    public var videoPresented = false
    /// Set when "Play Video" is tapped but the track has no HLS
    /// master to play: the message shows in Now Playing and the
    /// audio keeps playing.
    public private(set) var videoErrorKey: String?
    /// Guards the delayed video open (Now Playing must finish
    /// closing first): a track change, a stop, or a close bumps it
    /// and the pending open is discarded.
    private var videoOpenGeneration = 0
    /// Guards a track load (1.0.58, Yingxia
    /// `MusicPlaybackSession.generation`,
    /// `MusicPlaybackSession.swift:157`): `playCurrent` claims a run
    /// at its start and checks it after every await; a stop — or a
    /// newer load — bumps it, and the in-flight load discards its
    /// result instead of starting playback under a stopped or
    /// superseded track. Same pattern as `videoOpenGeneration`.
    private var playGeneration = 0
    /// The in-flight load (1.0.129): a new load cancels the
    /// previous one, as Yingxia cancels its `task` on every
    /// load and stop (`MusicPlaybackSession.swift:664,733,825`).
    /// Without this a superseded selection ran to completion —
    /// every rapid switch burned a full wave of channel and LX
    /// request budgets for a song nobody was waiting for, until
    /// the budgets ran out and playback stopped (Jack,
    /// 2026-12-11).
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    /// Start loading the queue's current track, cancelling any
    /// load still resolving the previous one.
    private func launchLoad(resumePosition: Double? = nil) {
        loadTask?.cancel()
        loadTask = Task { await playCurrent(resumePosition: resumePosition) }
    }
    /// The per-item `status` KVO (1.0.86, Yingxia `setItem`,
    /// `MusicPlaybackSession.swift:884-896`): held here, not in
    /// `PlayerObservationTokens`, because it is replaced with every
    /// new item — assigning a new observation invalidates the old
    /// one, so a stale item can never fail a newer track. Nil in
    /// `stop()` / `giveUpOnCurrentTrack()` and in `playCurrent`'s
    /// prologue, before the next item is created.
    @ObservationIgnored private var itemStatusObservation: NSKeyValueObservation?
    /// The start watchdog task (1.0.86, Yingxia `startWatch`,
    /// `MusicPlaybackSession.swift:148,174,911-916`): armed when an
    /// item is set, cancelled on real playback, on pause, on stop,
    /// and when a newer load supersedes this one.
    @ObservationIgnored private var startWatch: Task<Void, Never>?
    /// AVError.mediaServicesWereReset (Yingxia
    /// `MusicPlaybackSession.swift:920`): the system's media
    /// services restarted and the player itself is dead.
    private static let mediaServicesWereReset = -11819
    /// The run claimed by the synchronous staging of the current
    /// track (1.0.64, see `stageCurrentTrack`): `play()` stages
    /// in the tap's own transaction, and the async `playCurrent()`
    /// launched from it picks this run up instead of claiming a
    /// second one. Nil when nothing is staged — every other
    /// entry point stages at `playCurrent` start, as before.
    private var stagedRun: Int?

    /// The observation tokens (see `PlayerObservationTokens`):
    /// held in a plain non-actor holder because `deinit` is a
    /// nonisolated context in Swift 6 and cannot touch this
    /// `@MainActor` class's own properties — the holder's own
    /// `deinit` does the cleanup when the view model releases it.
    private let observationTokens = PlayerObservationTokens()
    private var consecutiveFailures = 0
    private static let maxConsecutiveFailures = 3
    /// Position of the last saved resume point (Yingxia
    /// `MusicPlaybackSession.lastSavedPosition`): the periodic
    /// save only writes once playback moved 5 s past it.
    private var lastSavedResumePosition: Double = 0

    /// The media resolved for the current track (audio source, HLS
    /// master URL for the video player, true length), in memory
    /// only — never persisted.
    private var resolvedMedia: ResolvedMedia?
    /// Known true length of the current track
    /// (`videoDetails.lengthSeconds`, else the listing duration).
    /// The display trusts this over the item clock (see
    /// PlaybackTimeline): the progressive itag-140 fallback can
    /// report ~2x the real duration with silence in the second half.
    private var trustedDuration: Double?
    /// The probe that verified the current channel stream (its
    /// format, duration and completeness, read from the file
    /// itself): the per-song quality switch asks whether the new
    /// stream can resume where this one is
    /// (`MusicRecovery.canResume`, 1.0.103). Nil for YouTube /
    /// own / local-file playback, which has no channel stream.
    private var currentProbe: MusicProbeResult?
    /// The channel stream now playing (nil for YouTube / own /
    /// local-file playback). The per-song quality switch compares
    /// the new stream's address against this one.
    private var currentResolvedStream: ResolvedSourceStream?
    /// The whole sourced selection now playing (stream + probe
    /// + candidate + untried routes): recovery (1.0.104, G11)
    /// refreshes and switches from it. Nil for YouTube / own /
    /// local-file playback.
    private var currentResolved: ResolvedSource?
    /// Whether the current stream is lossy while the settings
    /// wanted lossless (Yingxia `MusicPlaybackSelection.degraded`,
    /// `MusicResolution.swift:499`): the Now Playing status
    /// shows "Lossy quality" for it. Set on every mount.
    var currentDegraded = false
    /// The recovery machine for the current load (1.0.104,
    /// G11): at most two extra resolves per failed stream —
    /// refresh the same channel once, then switch to an
    /// untried one. Reset in `playCurrent`'s prologue.
    private var recovery = MusicRecovery()
    /// Whether this track's play is already in Recently Played
    /// (1.0.104, G14): Yingxia `MusicPlaybackSession.recordedPlay`
    /// (`MusicPlaybackSession.swift:177`): recorded once, when
    /// the player first reports `.playing` — not at mount, or a
    /// song that never sounded counts as played.
    private var recordedPlay = false
    /// When the player was last rebuilt after a media-services
    /// reset (1.0.104, G15): not again within a minute.
    private var playerReplacedAt: Date?
    /// The background grace held while a song resolves or
    /// loads (1.0.104, G16): released once it plays, pauses,
    /// stops or fails.
    private let backgroundGrace = BackgroundGrace(name: "Next song")
    /// The stall-at-end watch (1.0.104, G16): armed when the
    /// player starts waiting within 3 s of the end, it ends the
    /// song after 3 s of no sound there.
    private var endStallTask: Task<Void, Never>?
    /// Whether the player was waiting at the end on the last
    /// tick: the watch arms on the transition into waiting,
    /// not on every tick while waiting.
    private var wasWaitingAtEnd = false
    /// The in-flight per-song quality switch, if any (Yingxia
    /// `MusicPlaybackSession.qualityTask`): a new switch cancels
    /// the old one, and a track change or a stop cancels it too.
    private var qualityTask: Task<Void, Never>?
    /// Guard so the synthesized end-of-track fires once per track.
    private var hasSynthesizedEnd = false
    /// Whether this track's play has already been counted on its
    /// server (1.0.93, Yingxia `MusicServerScrobble`,
    /// `MusicServers.swift:773-785`, 65b207d): reset with
    /// `hasSynthesizedEnd` whenever a new track loads. The tick
    /// sets it when the due point is reached; the play-start
    /// scrobble (`submission: false`) does not set it — it is a
    /// now-playing notice, not the counted play.
    private var scrobbleSubmitted = false
    /// The current track's own lyric, fetched before the panel
    /// loads (1.0.93): the `savedLyrics` baseline for an own
    /// track, keyed by the mirror key so a stale fetch can never
    /// serve the wrong track. Only the current track is kept.
    private var ownLyricsKey: String?
    private var ownLyricsValue: Lyrics?
    /// Spotify tracks resolved to YouTube videoIds, in memory for
    /// the session only (track id -> YouTube videoId).
    private var resolvedVideoIDs: [String: String] = [:]
    /// The channel upstream that resolved the current sourced track
    /// ("vkeys · QQ"), shown as the audio source label; nil for
    /// YouTube / Spotify tracks (their label comes from
    /// `resolvedMedia`).
    private var resolvedChannelLabel: String?
    /// The display name of a channel / LX source / extension for
    /// the Channels sheet: the subscription's channel name, the
    /// LX source's name, the extension's name — falling back to
    /// the raw provider id when the source is gone.
    func channelDisplayName(for provider: String) -> String {
        if let channel = subscription?.listing.channels.first(where: { $0.id == provider }) {
            return channel.displayName(languageCode: Locale.current.language.languageCode?.identifier ?? "en")
        }
        if provider.hasPrefix("lx:"), let source = lxSources?.sources.first(where: { "lx:\($0.id)" == provider }) {
            return source.info.name
        }
        if provider.hasPrefix("ext:"), let ext = extSources?.extensions.first(where: { "ext:\($0.id)" == provider }) {
            return ext.name
        }
        return provider
    }
    /// The last sourced resolution's per-channel outcomes (the
    /// Channels sheet's rows): set when the current track
    /// resolves, cleared with the track. Prefetch does not touch
    /// it — the sheet is about the playing track, not the next.
    var channelAttempts: [ResolveAttempt] = []
    /// The provider the Channels sheet's row tap chose: the next
    /// resolution asks it first, then clears this (one-shot).
    private var preferredProviderForNextResolve: String?
    /// The channel-chain resolver for the current listing + settings.
    /// Rebuilt when the listing or the relevant settings change
    /// (rebuilding resets the in-memory request budgets — rare, and
    /// documented in SourceResolver).
    private var cachedResolver: SourceResolver?
    private var cachedResolverFingerprint = ""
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
    /// Cover art, in memory only, keyed by videoId. Never persisted:
    /// the track model stores only the cover URL, not image data.
    private var artworkCache: [String: MPMediaItemArtwork] = [:]
    private var lastNowPlayingUpdate = Date.distantPast
    private static let nowPlayingUpdateInterval: TimeInterval = 1.0

    init(
        client: InnerTubeClient = InnerTubeClient(),
        settingsStore: PluginSettingsStore? = nil,
        subscription: CloudMusicSubscription? = nil,
        lxSources: LXSourceLibraryStore? = nil,
        favoritesStore: FavoritesStore? = nil,
        extSources: ExtLibraryStore? = nil,
        historyStore: PlaybackHistoryStore? = nil,
        healthStore: SourceHealthStore? = nil,
        lyricsStore: LyricsStore? = nil,
        downloadsStore: DownloadsStore? = nil,
        log: @escaping (String) -> Void = { _ in }
    ) {
        self.client = client
        self.settingsStore = settingsStore
        self.subscription = subscription
        self.lxSources = lxSources
        self.favoritesStore = favoritesStore
        self.extSources = extSources
        self.historyStore = historyStore
        self.healthStore = healthStore
        self.lyricsStore = lyricsStore
        self.downloadsStore = downloadsStore
        self.log = log
        self.themeSettings = settingsStore?.settings ?? PluginSettings()
        // The lyrics store reads the online-TTML switch + mirror
        // URL from the same settings (1.0.9).
        self.lyricsStore?.settingsStore = settingsStore
        // (1.0.81) A cached song's own lyric is the baseline the
        // panel shows at once — Yingxia `loadLyrics`
        // (`App/MusicPlaybackSession.swift:1126-1148`). This
        // closure captures self, so it sits here, AFTER every
        // stored property is assigned: at its old place (before
        // `self.log = log`) Build #341 failed with "variable
        // 'self.log' used before being initialized" — a closure
        // may not capture self while any stored property is
        // still unassigned.
        self.lyricsStore?.savedLyrics = { [weak self] track in
            self?.downloadsStore?.lyrics(for: track)
                ?? self?.ownLyrics(for: track)
        }
        // Colour-theme forwarding (1.0.35, reworked 1.0.45):
        // the theme lives in the settings store, while the
        // player views observe this view model. The store is
        // an `ObservableObject`, so the old
        // `objectWillChange.send()` cannot stay — this model
        // is `@Observable` now and has no `objectWillChange`.
        // Instead the sink copies the settings into the
        // tracked `themeSettings` above, which is what the
        // views read (through `themeAccent` / `themeAmber`),
        // so a theme pick redraws the player views.
        // (1.0.69) The sink used to hang on
        // `settingsStore.objectWillChange`: Combine fires
        // `objectWillChange` in the @Published property's
        // `willSet`, BEFORE the new value is stored, so the
        // copy above always read the PREVIOUS theme — every
        // player-observed page (Now Playing, mini bar,
        // downloads, lyrics, search facet chips) lagged one
        // theme pick behind and only caught up after a
        // container restart re-read the persisted value in
        // `init`. `$settings` publishes AFTER the new value
        // lands, so the copy is the new theme and the pages
        // redraw at once. (Yingxia: `choose` assigns
        // `current` before persisting, App/ColorThemes.swift:
        // 412-416 — readers must see the new value.)
        settingsStore?.$settings.sink { [weak self] settings in
            guard let self else { return }
            self.themeSettings = settings
        }.store(in: &cancellables)
        // The holder needs the player to remove the time
        // observer in its own deinit (see PlayerObservationTokens).
        observationTokens.player = player
        configurePlayer()
        observationTokens.endObserver = NotificationCenter.default.addObserver(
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
        // (1.0.85) A resolved stream can still be a dead item:
        // a fast low-priority source can answer an address the
        // prober passes (`MusicProber` passes .m3u8, short
        // answers and network errors) that AVPlayer then cannot
        // play. Nothing watched the item's status, so the play
        // tail ran (replaceCurrentItem, player.play(),
        // isPlaying = true) and the dead item faked "playing"
        // forever — no sound, frozen progress, no error. The
        // player posts AVPlayerItemFailedToPlayToEndTime when an
        // item fails to play, so this observer — the same shape
        // as the end observer above, registered once in init —
        // routes that failure through the existing resolve
        // failure path (see handleItemFailed): the track shows
        // its error, and after two consecutive failures the
        // player gives up on it, exactly as a failed resolve
        // does. The guard keeps stale items out: a stop or a
        // newer tap replaces the current item first, so a late
        // failure from an old item never matches.
        observationTokens.itemFailedObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: nil, queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            Task { @MainActor in
                guard let item = notification.object as? AVPlayerItem,
                      item == self.player.currentItem else { return }
                await self.handleItemFailed()
            }
        }
        // Audio-session interruptions (phone call, Siri, alarm):
        // when the interruption ends and the system says resume,
        // re-activate the session and re-push the Now Playing
        // info — otherwise the status bar / Dynamic Island can
        // stay empty after the call even though playback resumes.
        observationTokens.interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil, queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            Task { @MainActor in
                guard let userInfo = notification.userInfo,
                      let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue: typeValue),
                      type == .ended else { return }
                let optionsValue = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
                guard options.contains(.shouldResume) else { return }
                try? AVAudioSession.sharedInstance().setActive(true)
                self.updateNowPlaying()
            }
        }
        // Downloads across backgrounding (1.0.80): backgrounding
        // starts (or keeps) the background task so transfers keep
        // going — the task is what keeps the app alive to finish
        // them, and it ends when the system ends it (see
        // `beginDownloadBackgroundTask`'s expiration handler, which
        // suspends the queue). Foregrounding wakes the queue so
        // anything suspended resumes from its breakpoint, and ends
        // the task — a foreground app does not need it. If the app
        // is killed while backgrounded, the relaunch resumes the
        // same way from `downloads-pending.json` (Yingxia `suspend`/
        // `wake`, `MusicDownloads.swift:185-193`).
        observationTokens.backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.beginDownloadBackgroundTask() }
        }
        observationTokens.foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                self.downloadQueue?.wake()
                self.endDownloadBackgroundTask()
            }
        }
        // The legacy remote-control registration the upstream
        // MusicPlugin also calls: make this app the remote-event
        // receiver alongside MPRemoteCommandCenter below.
        UIApplication.shared.beginReceivingRemoteControlEvents()
        registerRemoteCommands()
        // The pending-download queue (1.0.76): the transfer resolves
        // the track's direct audio URL and streams its bytes into a
        // `.part` file; the finisher adopts the file into the store.
        // Created here, at the end of init, so the closures can
        // capture self — and the queue's own init resumes whatever
        // was queued when the app last ran.
        downloadQueue = downloadsStore.map { store in
            DownloadQueue(
                directory: store.directory,
                transfer: { [weak self] item, report in
                    guard let self else { throw CancellationError() }
                    return try await self.downloadTransfer(item: item, report: report)
                },
                onFinished: { [weak self] item, result in
                    guard let self, let store = self.downloadsStore else { return }
                    // (1.0.79) An HLS result is a folder, adopted in
                    // place — the store only records it. A file
                    // result is a temp file, adopted by copy.
                    // (1.0.90) The probe is recorded HERE, at
                    // download time — Yingxia `resolve`
                    // (`MusicDownloads.swift:247`): the finished
                    // file's own head is sniffed once, and the
                    // extension is named from it
                    // (`Transfer.fileExtension`,
                    // `DownloadTransfer.swift:468-496`) — the same
                    // head `prepare` (`:161`) reads before the
                    // transfer, only later: the bytes are the
                    // stream's first bytes either way. The
                    // candidate is the one the resolve won (on
                    // the queue item since `downloadTransfer`).
                    // No extra request is made for either.
                    let queued = self.downloadQueue?.item(id: item.track.videoId)
                    let candidate = queued?.candidate
                    // (1.0.104, G18) The resolve's probe, when the
                    // run won one: the finisher records the full
                    // probe (codec, duration, completeness,
                    // evidence) with the song, not just the head
                    // sniff's container. Without one — own and
                    // YouTube runs — the old container-only record.
                    let queuedProbe = queued?.probe
                    let saved: DownloadedTrack
                    if let media = result.media {
                        let probe = queuedProbe.map { DownloadProbe(probe: $0, container: nil, isHLS: true) }
                            ?? DownloadProbe(container: nil, isHLS: true, byteLength: nil)
                        saved = try store.saveHLS(track: item.track, folder: result.fileURL, media: media, candidate: candidate, probe: probe)
                    } else {
                        let head = Self.transferHead(of: result.fileURL)
                        let ext = DownloadsStore.fileExtension(url: result.fileURL, mimeType: result.mimeType, head: head)
                        let byteLength = (try? FileManager.default.attributesOfItem(atPath: result.fileURL.path))?[.size] as? NSNumber
                        let container = MusicProber.sniff([UInt8](head))
                        let probe = queuedProbe.map { DownloadProbe(probe: $0, container: container, isHLS: false, byteLength: byteLength?.int64Value) }
                            ?? DownloadProbe(container: container, isHLS: false, byteLength: byteLength?.int64Value)
                        saved = try await store.save(
                            track: item.track,
                            from: result.fileURL,
                            fileExtension: ext,
                            candidate: candidate,
                            probe: probe
                        )
                    }
                    // (1.0.81) The lyric and the cover are saved
                    // beside the song — never allowed to fail the
                    // download itself (see `saveDownloadExtras`).
                    await self.saveDownloadExtras(for: item.track, saved: saved)
                }
            )
        }
        // `isDownloading` follows the queue (the Now Playing
        // download button disables while anything is on its way,
        // 1.0.9) — including whatever the queue resumed in its init.
        downloadQueue?.onPendingChange = { [weak self] in
            guard let self else { return }
            self.isDownloading = !(self.downloadQueue?.pending.isEmpty ?? true)
            // Nothing left on its way: the background task may end
            // — there is nothing to keep alive for.
            if self.downloadQueue?.pending.isEmpty == true {
                self.endDownloadBackgroundTask()
            }
        }
        isDownloading = !(downloadQueue?.pending.isEmpty ?? true)
        // (1.0.80) A download starts running: start the background
        // task that keeps it going after the app backgrounds —
        // Yingxia `onStart` (`MusicDownloads.swift:64-65`). The
        // queue's own init already resumed whatever was queued, so
        // a task is also started now when anything is already
        // running; later starts go through `onStart`.
        downloadQueue?.onStart = { [weak self] in
            guard let self else { return }
            self.beginDownloadBackgroundTask()
        }
        if downloadQueue?.pending.contains(where: \.isActive) == true {
            beginDownloadBackgroundTask()
        }
    }

    /// The player's settings and observers, again for each new player
    /// (1.0.104, G15): the -11819 rebuild calls this on the fresh
    /// player, so the tick, the volume rule and the AirPlay rule
    /// follow it. Yingxia `MusicPlaybackSession.configurePlayer`
    /// (`MusicPlaybackSession.swift:281-295`): volume, default rate,
    /// `allowsExternalPlayback = false` (AirPlay hands the address
    /// to a receiver that may play the FLAC itself, with static
    /// or not at all — #376), the time observer and the rate
    /// observation. Aloha has no volume or audiobook-speed setting,
    /// so those two lines have no counterpart here; the AirPlay
    /// rule and the time observer are the ported part. (The rate
    /// observation Yingxia adds has no Aloha counterpart either:
    /// Aloha reads `timeControlStatus` in the tick instead.)
    private func configurePlayer() {
        player.allowsExternalPlayback = false
        observationTokens.player = player
        observationTokens.timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            guard let self else { return }
            Task { @MainActor in await self.tick(time) }
        }
    }

    /// The 0.5 s tick: position / duration display, history on
    /// first `.playing`, the next song's preparation, the server
    /// scrobble due point, the synthesized end, and the end-stall
    /// watch. Runs on the main actor; never touches `isPlaying`
    /// (the 1.0.45 lesson).
    private func tick(_ time: CMTime) async {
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
        // (1.0.86) Real playback cancels the start watchdog:
        // the player reporting `.playing` is the sound
        // Yingxia's `statusChanged` waits for
        // (`MusicPlaybackSession.swift:1414-1419`, phase
        // `.loading` -> `.playing`, watch cancelled). This
        // only cancels a task — it does NOT set `isPlaying`
        // (the 1.0.45 lesson: the tick must not touch the
        // playing state, or NowPlayingView re-renders twice
        // a second). (1.0.104, G14/G16) The same first
        // `.playing` is where history is recorded (once per
        // track), the failure count resets and the notice
        // clears, the background grace is released, and
        // the next song's preparation is due-checked.
        if self.player.timeControlStatus == .playing {
            self.cancelStartWatch()
            self.backgroundGrace.release()
            if !self.recordedPlay, let track = self.currentTrack {
                self.recordedPlay = true
                self.consecutiveFailures = 0
                self.notice = nil
                self.recordStartedPlaying()
            }
            self.prepareNextIfDue()
            // (1.0.106) Levelling follows the loudness heard so
            // far, and a crossfade may be due (Yingxia tick:
            // `sound.follow(player.currentItem)` and
            // `crossfadeIfDue()`, `MusicPlaybackSession.swift`
            // tick). Both no-op while Sound is off.
            self.sound.follow(self.player.currentItem)
            self.crossfadeIfDue()
        }
        // (1.0.45) The tick does NOT set `isPlaying` any
        // more. It used to assign
        // `timeControlStatus == .playing` here on every
        // 0.5s tick — and `NowPlayingView` reads
        // `isPlaying` in its own body (artwork scale,
        // transport glyph), so the page re-ran — and
        // re-created the "..." menu — twice a second.
        // Yingxia's tick never touches its playing
        // state (`MusicPlaybackSession.tick`,
        // `MusicPlaybackSession.swift:1325-1337`: only
        // `position` / `duration`; `isPlaying` is
        // computed from `phase`, which changes only on
        // real transitions). `isPlaying` is still set
        // on every real transition below (pause /
        // resume / play / stop / track end), so
        // play/pause UI still follows immediately.
        // Save where listening is every few seconds of
        // playback (Yingxia `MusicPlaybackSession`
        // time-callback `saveResumePoint(force: false)`,
        // :1337): without this, killing the app mid-track
        // leaves a point for the previous track.
        if self.isPlaying {
            self.saveResumePoint(force: false)
        }
        // (1.0.93) A server play is counted once the song
        // is due — half of it, or 240 s into a long one
        // (Yingxia `MusicServerScrobble`,
        // `MusicServers.swift:773-785`, 65b207d; the due
        // point itself, `MusicPlaybackSession.swift:1445-1447`).
        // Once per track (`scrobbleSubmitted`, reset when
        // a new track loads); failures are silent.
        if !self.scrobbleSubmitted, let track = self.currentTrack,
           track.catalogIDs?[.server] != nil,
           MusicServerScrobble.isDue(position: reconciled.displayTime,
                                     duration: self.trustedDuration ?? reconciled.displayDuration) {
            self.scrobbleSubmitted = true
            MusicServerLibrary.shared.scrobble(track, submission: true)
        }
        if reconciled.hasEnded, !self.hasSynthesizedEnd, self.currentTrack != nil {
            self.hasSynthesizedEnd = true
            await self.handleTrackEnded()
        }
        // End stall (#3677, #3678 — Yingxia
        // `MusicPlaybackSession.watchForStallAtEnd` /
        // `MusicQueue.isAtEnd` + `isPastEnd`): AVPlayer can
        // stop a moment before a stream's end and wait there
        // for data that never comes, or run its clock past
        // the length after a seek — the song then neither
        // ends nor goes on. A clock past the length by the
        // clock lead ends the song at once; waiting within
        // the margin of the end arms a 3 s watch
        // (`watchForStallAtEnd`, 1.0.104, G16) — the tick
        // no longer counts the wait itself. Only while the
        // player is waiting to play (a real pause reports
        // `.paused`, and buffering at the start sits far
        // from the end), and only once per track
        // (`hasSynthesizedEnd`).
        if !self.hasSynthesizedEnd, self.currentTrack != nil,
           MusicEndStall.isPastEnd(position: reconciled.displayTime, duration: reconciled.displayDuration) {
            self.hasSynthesizedEnd = true
            await self.handleTrackEnded()
        } else if !self.hasSynthesizedEnd, self.currentTrack != nil {
            let waitingAtEnd = self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                && MusicEndStall.isAtEnd(position: reconciled.displayTime, duration: reconciled.displayDuration)
            if waitingAtEnd, !self.wasWaitingAtEnd {
                self.watchForStallAtEnd()
            } else if !waitingAtEnd {
                self.endStallTask?.cancel()
                self.endStallTask = nil
            }
            self.wasWaitingAtEnd = waitingAtEnd
        }
        // Keep lock screen / Control Center progress fresh,
        // throttled to ~1 s (this observer fires every 0.5 s).
        if Date().timeIntervalSince(self.lastNowPlayingUpdate) >= Self.nowPlayingUpdateInterval {
            self.updateNowPlaying()
        }
    }

    /// Ends the song when the player waits at its very end and no
    /// sound comes (1.0.104, G16): Yingxia
    /// `MusicPlaybackSession.watchForStallAtEnd`
    /// (`MusicPlaybackSession.swift:1558-1569`): 3 s wait within 3 s
    /// of the end. Aloha has no `phase` / `seekingTo` to guard on
    /// (stated gap): the generation, the waiting state, the
    /// at-end check and `hasSynthesizedEnd` guard instead.
    private func watchForStallAtEnd() {
        endStallTask?.cancel()
        let run = playGeneration
        endStallTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(MusicEndStall.endStallWait))
            guard let self, !Task.isCancelled, self.playGeneration == run,
                  !self.hasSynthesizedEnd, self.currentTrack != nil,
                  self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
                  MusicEndStall.isAtEnd(position: self.currentTime, duration: self.duration) else { return }
            self.log("Stuck at \(self.currentTime)s of \(self.duration)s: the song ends here")
            self.hasSynthesizedEnd = true
            await self.handleTrackEnded()
        }
    }

    // MARK: - Playback entry points

    /// Start a playlist at a track index. `collection` is the
    /// album or playlist the tracks come from (Yingxia
    /// `MusicQueue.collection`, `MusicQueue.swift:11`): when set,
    /// Recently Played records the collection instead of each song.
    /// Nil for loose track lists (search results, saved playlists,
    /// history) — those record the track.
    public func play(playlist: SavedPlaylist, at index: Int, collection: MusicCollection? = nil, savedPlaylist: SavedPlaylist? = nil) {
        self.playlist = playlist
        detachedTrack = nil
        dropPrepared()
        // PlaybackQueue's init already positions at `index`.
        self.queue = PlaybackQueue(tracks: playlist.tracks, startIndex: index, collection: collection, savedPlaylist: savedPlaylist)
        // (1.0.64) Stage the track synchronously, in the tap's own
        // transaction (see `stageCurrentTrack`): the Continue card
        // leaving and the mini bar appearing are one view update
        // with the tap, as in Yingxia — the async Task below only
        // resolves the stream, it no longer publishes the track.
        stagedRun = stageCurrentTrack()
        launchLoad()
    }

    /// Shuffle play (1.0.42): the whole list is shuffled and a
    /// random track starts — Yingxia `MusicQueue.shuffled(tracks)`
    /// (`MusicQueue.swift:22-26`). Not "play track 0, then
    /// shuffle the rest": the first track is random too. (The
    /// mid-playback `toggleShuffle` still keeps the current track
    /// first — that one matches Yingxia and stays.)
    public func playShuffled(playlist: SavedPlaylist, collection: MusicCollection? = nil, savedPlaylist: SavedPlaylist? = nil) {
        self.playlist = playlist
        detachedTrack = nil
        dropPrepared()
        var order = Array(playlist.tracks.indices)
        order.shuffle()
        self.queue = PlaybackQueue(
            tracks: playlist.tracks,
            startIndex: order.first ?? 0,
            isShuffling: true,
            order: order,
            collection: collection,
            savedPlaylist: savedPlaylist)
        launchLoad()
    }

    /// Play the downloaded table from a track (1.0.77). Yingxia
    /// `MusicDownloadsView.list` (`App/MusicDownloadsView.swift:90`):
    /// `store.music.play(MusicQueue(tracks: tracks, start: index,
    /// source: Self.title))` — the whole table is the queue, so
    /// Next / Previous keep working and each song plays from its
    /// file (`playCurrent`'s local branch, Yingxia `loadCurrent`,
    /// `MusicPlaybackSession.swift:784-790`). The synthetic
    /// playlist is the collection pages' pattern
    /// (`MusicCollectionView`, `playTracks(from:)`): it only names
    /// the queue, so the resume point reads "Cached Songs"
    /// instead of a stale playlist's title.
    public func playLocalTracks(_ tracks: [PlaylistTrack], at index: Int) {
        guard !tracks.isEmpty else { return }
        playlist = SavedPlaylist(
            playlistId: "downloads",
            title: L.string("downloads.title"),
            sourceInput: "",
            isComplete: true,
            tracks: tracks,
            source: tracks.first?.source
        )
        detachedTrack = nil
        dropPrepared()
        self.queue = PlaybackQueue(tracks: tracks, startIndex: index)
        // (1.0.64) Stage the track synchronously, in the tap's own
        // transaction, like `play(playlist:at:)`.
        stagedRun = stageCurrentTrack()
        launchLoad()
    }

    /// Shuffle the downloaded table (1.0.77). Yingxia header
    /// (`App/MusicDownloadsView.swift:145-147`):
    /// `MusicQueue.shuffled(tracks, source: Self.title)` — the
    /// whole list shuffled, first track random too
    /// (`playShuffled`'s shape, 1.0.42).
    public func playLocalTracksShuffled(_ tracks: [PlaylistTrack]) {
        guard !tracks.isEmpty else { return }
        playlist = SavedPlaylist(
            playlistId: "downloads",
            title: L.string("downloads.title"),
            sourceInput: "",
            isComplete: true,
            tracks: tracks,
            source: tracks.first?.source
        )
        detachedTrack = nil
        dropPrepared()
        var order = Array(tracks.indices)
        order.shuffle()
        self.queue = PlaybackQueue(
            tracks: tracks,
            startIndex: order.first ?? 0,
            isShuffling: true,
            order: order)
        stagedRun = stageCurrentTrack()
        launchLoad()
    }

    /// Jump to a track inside the current queue.
    public func playTrack(at index: Int) {
        guard var queue else { return }
        guard queue.jump(to: index) != nil else { return }
        detachedTrack = nil
        self.queue = queue
        launchLoad()
    }

    public func togglePlayPause() {
        if player.timeControlStatus == .playing {
            pause()
        } else {
            resume()
        }
    }

    private func pause() {
        // (1.0.106) A fading-out tail ends now, faded away
        // within 80 ms rather than cut (Yingxia `pause`,
        // `MusicPlaybackSession.swift:694-701`).
        endTail(quick: true)
        player.pause()
        isPlaying = false
        // (1.0.86) A user pause inside the start window must not
        // count as a failure: the watchdog is cancelled outright,
        // and its fire condition also requires `isPlaying`.
        cancelStartWatch()
        // (1.0.104, G16) A pause releases the background grace:
        // nothing is resolving or loading while paused.
        backgroundGrace.release()
        recordHistoryPosition()
        saveResumePoint(force: true)
        updateNowPlaying()
    }

    private func resume() {
        configureAudioSession()
        if player.currentItem != nil {
            player.play()
            isPlaying = true
        } else {
            launchLoad()
        }
        updateNowPlaying()
    }

    public func nextTrack() {
        // Detached track (removed upstream by a background sync):
        // finish it, then continue with the fresh queue from its start.
        if detachedTrack != nil {
            detachedTrack = nil
            launchLoad()
            return
        }
        guard var queue else { return }
        guard queue.next() != nil else {
            // Nowhere to move to (the end, with repeat off or
            // Repeat One at the last track): nothing happens —
            // Yingxia's `advance` just returns there
            // (`MusicPlaybackSession.swift:522-524`). The Next
            // button is disabled in this state anyway
            // (`hasNext`), so this only answers a stray remote
            // command; ending the queue is `handleTrackEnded`'s
            // job, not Next's.
            self.queue = queue
            return
        }
        self.queue = queue
        launchLoad()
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
        launchLoad()
    }

    public func toggleShuffle() {
        guard var queue else { return }
        queue.toggleShuffle()
        self.queue = queue
        dropPrepared()
        dropIncoming()
    }

    public func cycleRepeatMode() {
        guard var queue else { return }
        queue.cycleRepeatMode()
        self.queue = queue
        dropPrepared()
        dropIncoming()
    }

    /// Set the repeat mode directly (1.0.9): PlaybackQueue only
    /// exposes cycling, so cycle until it matches (at most two
    /// steps) instead of touching the core type.
    public func setRepeatMode(_ mode: RepeatMode) {
        guard var queue else { return }
        while queue.repeatMode != mode { queue.cycleRepeatMode() }
        self.queue = queue
    }

    /// Tracks still to play, in play order, with their playlist
    /// index (1.0.9): the Up Next panel and the turntable rack.
    public var upNextTracks: [(index: Int, track: PlaylistTrack)] {
        guard let queue else { return [] }
        let position = queue.order.firstIndex(of: queue.currentIndex) ?? 0
        return queue.order.dropFirst(position + 1).map { (index: $0, track: queue.tracks[$0]) }
    }

    /// Remove a track from the queue (1.0.9, Up Next long-press).
    /// Removing the current track advances first; the queue is
    /// rebuilt through `replaceTracks` (the core type has no
    /// remove), keeping shuffle / repeat settings. Removing the
    /// last track stops playback.
    public func removeFromQueue(trackIndex: Int) {
        guard let queue, queue.tracks.indices.contains(trackIndex) else { return }
        let removedVideoId = queue.tracks[trackIndex].videoId
        if trackIndex == queue.currentIndex { nextTrack() }
        guard var updated = self.queue else { return }
        var tracks = updated.tracks
        guard let idx = tracks.firstIndex(where: { $0.videoId == removedVideoId }) else { return }
        tracks.remove(at: idx)
        if tracks.isEmpty {
            stop()
            return
        }
        _ = updated.replaceTracks(tracks)
        self.queue = updated
        dropPrepared()
        dropIncoming()
    }

    /// Insert a track right after the current one (1.0.9,
    /// search long-press "Play Next"). The insert is in the
    /// canonical track list, so with shuffle off it is exactly
    /// next; with shuffle on, the rebuilt order keeps the
    /// current track first and the inserted one near the front.
    public func playNext(track: PlaylistTrack) {
        guard var queue else { return }
        var tracks = queue.tracks
        if let dup = tracks.firstIndex(where: { $0.videoId == track.videoId }) {
            tracks.remove(at: dup)
        }
        let at = min(queue.currentIndex + 1, tracks.count)
        tracks.insert(track, at: at)
        _ = queue.replaceTracks(tracks)
        self.queue = queue
        dropPrepared()
        dropIncoming()
    }

    /// Play several tracks next, in their order (1.0.93, the picker's "Play Next" —
    /// Yingxia `MusicPickerActions` plays the picked songs with `store.music.playNext(picked)`).
    /// The batch goes in right after the current track, in order; tracks already in the queue
    /// are not duplicated (the `enqueue(tracks:)` rule, 1.0.40).
    public func playNext(tracks newTracks: [PlaylistTrack]) {
        guard var queue else { return }
        var tracks = queue.tracks
        let fresh = newTracks.filter { track in
            !tracks.contains(where: { $0.videoId == track.videoId })
        }
        guard !fresh.isEmpty else { return }
        let at = min(queue.currentIndex + 1, tracks.count)
        tracks.insert(contentsOf: fresh, at: at)
        _ = queue.replaceTracks(tracks)
        self.queue = queue
        dropPrepared()
        dropIncoming()
    }

    /// Append a track to the end of the queue (1.0.9, search
    /// long-press "Add to Up Next"). A track already in the
    /// queue is not duplicated.
    public func enqueue(track: PlaylistTrack) {
        guard var queue else { return }
        guard !queue.tracks.contains(where: { $0.videoId == track.videoId }) else { return }
        var tracks = queue.tracks
        tracks.append(track)
        _ = queue.replaceTracks(tracks)
        self.queue = queue
        dropPrepared()
        dropIncoming()
    }

    /// Append tracks to the end of the queue (1.0.40, liked-songs
    /// "Add to Up Next" — Yingxia `MusicLikedView.header` adds the
    /// shown list with `store.music.addToUpNext(tracks)`). Tracks
    /// already in the queue are not duplicated.
    public func enqueue(tracks newTracks: [PlaylistTrack]) {
        guard var queue else { return }
        var tracks = queue.tracks
        for track in newTracks where !tracks.contains(where: { $0.videoId == track.videoId }) {
            tracks.append(track)
        }
        _ = queue.replaceTracks(tracks)
        self.queue = queue
        dropPrepared()
        dropIncoming()
    }

    /// Retry the current track (1.0.9): the transport's retry
    /// button when a track failed to resolve.
    public func retryCurrentTrack() {
        guard currentTrack != nil else { return }
        consecutiveFailures = 0
        errorKey = nil
        launchLoad()
    }

    public func seek(to seconds: Double) {
        guard player.currentItem != nil else { return }
        // (1.0.106) Yingxia `seek` ends the tail
        // (`MusicPlaybackSession.swift:703-706`); the incoming
        // crossfade song was timed for the old position, so it
        // goes too and is remade if the new position is due.
        endTail(quick: true)
        dropIncoming()
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
        currentTime = seconds
        updateNowPlaying()
    }

    public func stop() {
        recordHistoryPosition()
        saveResumePoint(force: true)
        // (1.0.58) Invalidate any in-flight load: a track still
        // resolving when the listener hits Stop must not start
        // playing once its stream arrives (Jack 2026-12-09 03:14 HST:
        // the song played with no mini bar). Yingxia
        // `MusicPlaybackSession.stop()`
        // (`MusicPlaybackSession.swift:724-726`) rotates its
        // `generation` the same way; `playCurrent` checks it after
        // every await. The resolving spinner ends here too, so the
        // stale load's `defer` (guarded on the same generation)
        // cannot leave it stuck on — or clear a newer load's.
        playGeneration += 1
        loadTask?.cancel()
        loadTask = nil
        isResolving = false
        cancelStartWatch()
        itemStatusObservation = nil
        endStallTask?.cancel()
        endStallTask = nil
        wasWaitingAtEnd = false
        backgroundGrace.release()
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepTimerRemaining = nil
        sleepTimerMinutes = nil
        sleepTimerDeadline = nil
        sleepEndsWithItem = false
        // (1.0.106) Yingxia `stop`: tear the item down (the
        // sound tap finishes, keeping a nearly-heard measure)
        // and drop the incoming crossfade song
        // (`MusicPlaybackSession.swift:724-731`).
        endTail(quick: true)
        dropIncoming()
        sound.finish(player.currentItem)
        player.pause()
        player.replaceCurrentItem(with: nil)
        isPlaying = false
        currentTrack = nil
        currentTime = 0
        duration = 0
        videoErrorKey = nil
        videoPresented = false
        videoOpenGeneration += 1
        nowPlayingPresented = false
        detachedTrack = nil
        resolvedMedia = nil
        resolvedChannelLabel = nil
        trustedDuration = nil
        currentProbe = nil
        currentResolvedStream = nil
        currentResolved = nil
        currentDegraded = false
        qualityTask?.cancel()
        qualityTask = nil
        notice = nil
        mvMedia = nil
        foundMusicVideoTrackId = nil
        foundMusicVideoMedia = nil
        audioItemBeforeVideo = nil
        dropPrepared()
        clearNowPlaying()
    }

    /// Give up on the current track after repeated resolution
    /// failures — WITHOUT clearing it (Jack 2026-12-08 10:11 HST:
    /// a tapped search song showed the mini bar, never played,
    /// and the bar vanished with no explanation). `stop()` used
    /// to run here: it nils `currentTrack`, which hides the mini
    /// bar, closes Now Playing, and makes the transport retry
    /// (which guards on `currentTrack != nil`) unreachable — so
    /// the failure was invisible and unrecoverable. This keeps
    /// the audio stopped and the error (`errorKey`, set by the
    /// caller to the failure's own localization key) on screen:
    /// the bar stays, Now Playing stays open on the error, and
    /// the retry button can try the same track again.
    private func giveUpOnCurrentTrack() {
        recordHistoryPosition()
        saveResumePoint(force: true)
        cancelStartWatch()
        itemStatusObservation = nil
        endStallTask?.cancel()
        endStallTask = nil
        wasWaitingAtEnd = false
        backgroundGrace.release()
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepTimerRemaining = nil
        sleepTimerMinutes = nil
        sleepTimerDeadline = nil
        endTail(quick: true)
        dropIncoming()
        sound.finish(player.currentItem)
        player.pause()
        player.replaceCurrentItem(with: nil)
        isPlaying = false
        currentTime = 0
        duration = 0
        videoErrorKey = nil
        videoPresented = false
        videoOpenGeneration += 1
        detachedTrack = nil
        resolvedMedia = nil
        resolvedChannelLabel = nil
        trustedDuration = nil
        currentProbe = nil
        currentResolvedStream = nil
        currentResolved = nil
        currentDegraded = false
        qualityTask?.cancel()
        qualityTask = nil
        notice = nil
        mvMedia = nil
        foundMusicVideoTrackId = nil
        foundMusicVideoMedia = nil
        audioItemBeforeVideo = nil
        dropPrepared()
        clearNowPlaying()
        // currentTrack, errorKey and nowPlayingPresented stay:
        // the failure stays visible with its retry.
    }

    /// Count one play failure and either give up on the track
    /// (three in a row — the 1.0.32 rule: the failed track stays
    /// on screen with its error and the retry, instead of being
    /// cleared) or advance to the next track after a 1.5 s pause.
    /// Shared by the resolve-failure catches in `playCurrent`
    /// and by `handleItemFailed`, so a dead item follows exactly
    /// the same path as a failed resolve. `run` is the load
    /// generation that failed (1.0.58): a newer load or a stop
    /// in the meantime abandons the count and the advance.
    /// `stopAtOnce` is the no-channels case (Yingxia
    /// `MusicQueue.skipsAfterFailure`, `MusicQueue.swift:95-98`):
    /// no channel exists and nothing was even asked, so there is
    /// nothing to advance to — give up at once without counting.
    /// (1.0.103: threshold 2 → 3, delay 1 s → 1.5 s, per Yingxia
    /// `MusicQueue.failuresBeforeStopping` / `songFailed`.)
    private func notePlayFailure(run: Int, stopAtOnce: Bool = false) async {
        guard playGeneration == run else { return }
        if stopAtOnce {
            giveUpOnCurrentTrack()
            return
        }
        consecutiveFailures += 1
        if consecutiveFailures >= 3 {
            log("Three consecutive play failures - stopping auto-advance")
            giveUpOnCurrentTrack()
        } else {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard playGeneration == run else { return }
            nextTrack()
        }
    }

    /// A notice that only confirms a tap: shown for a few seconds,
    /// not until the next song (Yingxia
    /// `MusicPlaybackSession.flash`,
    /// `MusicPlaybackSession.swift:609-616`).
    private func flash(_ text: String) {
        notice = text
        Task {
            try? await Task.sleep(for: .seconds(3))
            if notice == text { notice = nil }
        }
    }

    /// (1.0.85) The current item failed to play: the address a
    /// route resolved cannot be played (dead link, unsupported
    /// container, expired address the prober passed through).
    /// This is a resolve failure in everything but timing — the
    /// stream was trusted, the item was mounted, `isPlaying` was
    /// set — so it goes through the same path: show the
    /// no-resource error, count the failure, and either advance
    /// or give up. The `isPlaying` guard keeps a paused dead
    /// item from auto-advancing: pausing does not move the
    /// generation, so without it a failure surfacing after a
    /// manual pause would still jump to the next track.
    /// (1.0.86) Now delegates to `handleDeadItem`, so a failed
    /// item first gets the one automatic re-resolve before the
    /// error/advance path runs.
    private func handleItemFailed() async {
        guard isPlaying else { return }
        await handleDeadItem(run: playGeneration)
    }

    /// Cancel the start watchdog without firing it (1.0.86).
    private func cancelStartWatch() {
        startWatch?.cancel()
        startWatch = nil
    }

    /// Arm the start watchdog for this run (1.0.86) — Yingxia
    /// `MusicPlaybackSession.setItem`
    /// (`MusicPlaybackSession.swift:911-916`, baseline 36053c0):
    /// after the item is set, 10 seconds (`startWindow`, :174)
    /// with no sound counts as a play failure ("no sound within
    /// 10 s"). The decision itself is `PlaybackStartWatch`: the
    /// player must still be waiting (not `.playing`, not
    /// `.paused`) and the item clock must not have moved 1 s from
    /// where it was armed. A user pause cancels the watch
    /// outright (see `pause()`), so a pause inside the window
    /// can never fire it; a `.waitingToPlayAtSpecifiedRate`
    /// state keeps it alive, per Yingxia `statusChanged`
    /// (:1414-1419, waiting sends the phase back to `.loading`).
    private func armStartWatch(run: Int) {
        cancelStartWatch()
        let armedAt = Date()
        let itemTime = player.currentItem?.currentTime().seconds ?? 0
        let watch = PlaybackStartWatch(armedItemTime: itemTime)
        startWatch = Task { [weak self] in
            try? await Task.sleep(for: .seconds(PlaybackStartWatch.defaultWindowSeconds))
            guard let self, !Task.isCancelled else { return }
            guard self.playGeneration == run, self.isPlaying else { return }
            let state: PlaybackStartWatch.StartState
            switch self.player.timeControlStatus {
            case .playing: state = .playing
            case .paused: state = .paused
            case .waitingToPlayAtSpecifiedRate: state = .waiting
            @unknown default: state = .waiting
            }
            let now = self.player.currentItem?.currentTime().seconds ?? 0
            guard watch.isStalled(
                state: state, itemTime: now,
                elapsedSeconds: Date().timeIntervalSince(armedAt)
            ) else { return }
            self.log("Start watchdog: no sound within 10 s for \(self.currentTrack?.videoId ?? "?")")
            await self.handleStartStall(run: run)
        }
    }

    /// Watch this item's `status` (1.0.86) — Yingxia
    /// `MusicPlaybackSession.setItem`
    /// (`MusicPlaybackSession.swift:884-896`, baseline 36053c0):
    /// `item.observe(\.status)` fails the track on `.failed`.
    /// A stalled item (status `.unknown` or `.readyToPlay`, empty
    /// buffer, `timeControlStatus` stuck waiting) never posts the
    /// 1.0.85 end-time notification, so without this KVO it sat
    /// on screen faking "playing" forever. The observation is
    /// replaced with every new item (see `itemStatusObservation`),
    /// and the handler checks the item is still the current one
    /// and the run is still live, so a late failure from an old
    /// item never touches a newer track.
    private func observeItemStatus(_ item: AVPlayerItem, run: Int) {
        itemStatusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor [weak self] in
                guard let self,
                      item == self.player.currentItem,
                      self.playGeneration == run,
                      self.isPlaying else { return }
                let code = (item.error as NSError?)?.code
                if code == Self.mediaServicesWereReset {
                    // -11819: the system's media services restarted
                    // and the player itself is dead — Yingxia
                    // rebuilds the player (`replacePlayer`,
                    // `MusicPlaybackSession.swift:1029-1050`) and
                    // sets the song again where it was, paused if
                    // it was; not again within a minute, and when
                    // the services fail again that soon it stops on
                    // the song instead (`mediaServicesStillDown`,
                    // `:1052-1060`). Ported here (1.0.104, G15):
                    // the player is a `var` now, and
                    // `configurePlayer` re-wires the time observer
                    // onto the fresh one; the end / failure /
                    // interruption observers watch `object: nil`
                    // and the remote commands target the shared
                    // command center, so neither is player-bound.
                    self.log("Item failed: media services were reset (-11819); rebuilding the player")
                    if self.replacePlayer(run: run) { return }
                    await self.mediaServicesStillDown(run: run)
                    return
                }
                self.log("Item failed: status .failed (\(code.map(String.init) ?? "-"))")
                await self.handleDeadItem(run: run)
            }
        }
    }

    /// The system's media services restarted (-11819): the player
    /// is dead, and every song set on it fails at once, on every
    /// channel and even from a download, until the app is quit.
    /// Makes a new player and sets the song again where it was,
    /// paused if it was. Not again within a minute, so a player
    /// that fails the same way at once takes the usual way of a
    /// failure. Yingxia `MusicPlaybackSession.replacePlayer`
    /// (`MusicPlaybackSession.swift:1029-1050`). Returns false
    /// when the minute is not up yet (the caller then stops on
    /// the song instead).
    private func replacePlayer(run: Int) -> Bool {
        guard playerReplacedAt.map({ Date().timeIntervalSince($0) > 60 }) ?? true else { return false }
        playerReplacedAt = Date()
        let at = currentTime > 1 ? currentTime : 0
        let paused = player.timeControlStatus == .paused
        log("Media services were reset: new player at \(at)s")
        cancelStartWatch()
        // The old player's time observer dies with it: remove it
        // before the swap, exactly as Yingxia does, so the tokens
        // holder never points a stale observer at the new player.
        if let timeObserver = observationTokens.timeObserver, let oldPlayer = observationTokens.player {
            oldPlayer.removeTimeObserver(timeObserver)
        }
        observationTokens.timeObserver = nil
        itemStatusObservation = nil
        // (1.0.106) Yingxia `replacePlayer` tears the item down
        // and drops the incoming song before the swap
        // (`MusicPlaybackSession.swift:1036-1042`).
        endTail(quick: true)
        dropIncoming()
        sound.finish(player.currentItem)
        player.pause()
        player.replaceCurrentItem(with: nil)
        player = AVPlayer()
        configurePlayer()
        let resumeAt = at >= 1 ? at : nil
        if let resolved = currentResolved {
            // The same channel stream, on the new player, at the
            // same second.
            switchStream(to: resolved, at: resumeAt, run: run)
        } else if let media = resolvedMedia, let track = currentTrack {
            // The same YouTube audio, on the new player, at the
            // same second.
            let item = AVPlayerItem(url: media.audio.url)
            observeItemStatus(item, run: run)
            let deferred = attachSound(to: item, track: track,
                                       duration: media.trueDurationSeconds ?? track.durationSeconds,
                                       url: media.audio.url, run: run)
            player.replaceCurrentItem(with: item)
            trustedDuration = media.trueDurationSeconds ?? track.durationSeconds
            currentTime = resumeAt ?? 0
            duration = trustedDuration ?? 0
            if !deferred { player.play() }
            armStartWatch(run: run)
            isPlaying = true
            if let resumeAt { player.seek(to: CMTime(seconds: resumeAt, preferredTimescale: 600)) }
            updateNowPlaying()
        } else if let track = currentTrack, let selection = localSelection(for: track) {
            // A cached file, on the new player, at the same second.
            startLocalFile(selection: selection, track: track, resumePosition: resumeAt, run: run)
        } else if currentTrack != nil {
            // An own track: no stream is kept, so load it again at
            // the same second.
            launchLoad(resumePosition: resumeAt)
        } else { return true }
        if paused {
            player.pause()
            isPlaying = false
        }
        return true
    }

    /// The media services failed again within a minute of the new
    /// player: every channel and every song fails the same way at
    /// once while they are down, so trying the other channels and
    /// then the next songs only skips through the queue. Stop on
    /// this song instead; playing it again tries again, with a new
    /// player once the minute is up. Yingxia
    /// `MusicPlaybackSession.mediaServicesStillDown`
    /// (`MusicPlaybackSession.swift:1052-1060`).
    private func mediaServicesStillDown(run: Int) async {
        guard playGeneration == run else { return }
        log("Media services still reset: stopped on the song")
        cancelStartWatch()
        errorKey = "play.mediaServicesStopped"
        giveUpOnCurrentTrack()
    }

    /// The start watchdog fired (1.0.86): the item never sounded
    /// within 10 s. Same dead-item path as a failed status.
    private func handleStartStall(run: Int) async {
        await handleDeadItem(run: run)
    }

    /// A set item turned out dead — status `.failed` (the KVO
    /// above), the start watchdog (no sound within 10 s), or the
    /// existing FailedToPlayToEndTime observer (1.0.85).
    /// (1.0.104, G11) Yingxia `MusicPlaybackSession.playbackFailed`
    /// (`MusicPlaybackSession.swift:1355-1396`): refresh the same
    /// channel once (its address may have expired), then switch to
    /// a channel not tried yet, with at most two resolutions per
    /// recovery; then stop and offer Retry. A refreshed stream
    /// resumes at the same second when it is the same recording
    /// (`MusicRecovery.canContinue`); another version must not
    /// take over at the same second — the song fails with
    /// "different version, choose a channel" instead. A dead
    /// YouTube / own / local item has no channel to recover
    /// through, so it fails straight through `notePlayFailure`.
    /// A failed refresh advances the machine the same way
    /// (`playbackFailedAgain`, `:1400-1405`).
    private func handleDeadItem(run: Int) async {
        guard playGeneration == run, isPlaying, let track = currentTrack else { return }
        guard let resolved = currentResolved, let failed = resolved.candidate.musicCandidate else {
            errorKey = SourceError.noResource.localizationKey
            log("Play failed: dead item with no channel to recover through")
            await notePlayFailure(run: run)
            return
        }
        let at = currentTime
        let previous = currentProbe
        cancelStartWatch()
        switch recovery.next(failed: failed, untried: resolved.untried) {
        case .giveUp:
            errorKey = "play.mediaServicesStopped"
            giveUpOnCurrentTrack()
        case .refresh(let candidate), .switchTo(let candidate):
            let settings = settingsStore?.settings ?? PluginSettings()
            guard let resolver = resolver(for: settings) else {
                errorKey = SourceError.noResource.localizationKey
                await notePlayFailure(run: run)
                return
            }
            let preference = MusicQualityPreference.from(settings.audioQuality)
            let isRefresh = candidate == failed
            do {
                var chosen = try await resolver.refresh(
                    candidate: candidate, track: track, preference: preference,
                    key: settings.key(for: "hyw"),
                    requireCompleteLossless: preference == .losslessOnly)
                guard playGeneration == run else { return }
                // The tried candidate leaves the untried list, as
                // Yingxia's `chosen.untried = alternatives.filter
                // { $0 != candidate }` does.
                chosen = ResolvedSource(
                    stream: chosen.stream, candidate: chosen.candidate, probe: chosen.probe,
                    untried: resolved.untried.filter { $0 != candidate }, degraded: chosen.degraded)
                if isRefresh {
                    // The same channel, a fresh address: resume
                    // where it stopped, as Yingxia does for a
                    // refresh (`candidate == selection.candidate`).
                    switchStream(to: chosen, at: at >= 1 ? at : nil, run: run)
                } else if let previous, let nextProbe = chosen.probe,
                          MusicRecovery.canContinue(at: at, from: previous, to: nextProbe) {
                    switchStream(to: chosen, at: at >= 1 ? at : nil, run: run)
                } else if chosen.probe == nil || previous == nil {
                    // No probe to judge the version by (the resolver
                    // was built without a prober): switch, but from
                    // the start — the `playQuality` pattern for an
                    // unknown probe, not the different-version error.
                    switchStream(to: chosen, at: nil, run: run)
                } else {
                    // Another version must not take over at the same
                    // second: the viewer decides. The new selection
                    // is kept, so the Channels sheet can pick it.
                    currentResolved = chosen
                    currentProbe = chosen.probe
                    currentResolvedStream = chosen.stream
                    resolvedChannelLabel = chosen.stream.upstream
                    currentDegraded = chosen.degraded
                    sound.finish(player.currentItem)
                    player.pause()
                    player.replaceCurrentItem(with: nil)
                    isPlaying = false
                    errorKey = "play.differentRecording"
                }
                await refreshChannelAttempts()
            } catch {
                guard playGeneration == run else { return }
                log("Recovery resolve failed for \(candidate.provider): \(error)")
                await handleDeadItemAgain(candidate: candidate, run: run)
            }
        }
    }

    /// A recovery resolve failed: the machine advances with the
    /// failed candidate recorded, exactly as Yingxia's
    /// `playbackFailedAgain` does
    /// (`MusicPlaybackSession.swift:1400-1405`).
    private func handleDeadItemAgain(candidate: MusicCandidate, run: Int) async {
        guard playGeneration == run, isPlaying, currentTrack != nil else { return }
        if let resolved = currentResolved {
            currentResolved = ResolvedSource(
                stream: resolved.stream, candidate: candidate.downloadCandidate, probe: resolved.probe,
                untried: resolved.untried, degraded: resolved.degraded)
        }
        await handleDeadItem(run: run)
    }


    public func clearError() {
        errorKey = nil
    }

    // MARK: - Download, local playback, sleep timer (1.0.9)

    /// Download a track's audio as a direct file (1.0.9): resolve
    /// the track through the normal chain and save the direct
    /// link into the downloads library. An HLS-only resolution is
    /// cached as a folder — master followed, playlist localized,
    /// segments downloaded beside it (1.0.79, audit item 7). The
    /// saved extension comes from the download response's MIME type
    /// (1.0.71): the temp file is `CFNetworkDownload_*.tmp` and its
    /// URL carries no usable extension.
    /// Queue a track's audio for caching (1.0.76): the song joins
    /// the downloads queue (`DownloadQueue`) and the queue fetches
    /// it two at a time, with progress on the downloads page. The
    /// call returns once the song is queued — it no longer waits
    /// for the file. A direct (progressive / file) link streams
    /// into a `.part` file; an HLS media playlist downloads as a
    /// folder — master followed, playlist localized, segments
    /// fetched four at a time (1.0.79). Either way a failed song
    /// lands on the queue's failed row with its reason, and a retry
    /// starts it again.
    /// extension comes from the download response's MIME type
    /// (1.0.71).
    public func download(track: PlaylistTrack) async {
        guard let queue = downloadQueue else {
            errorKey = "download.notReady"
            return
        }
        // (1.0.100) Already saved is not downloaded again — Yingxia
        // `download(_:from:)` (`Sources/TVCore/MusicDownloads.swift:106-122`)
        // skips an existing item unless it failed or is paused. The
        // queue's `enqueue` already dedupes songs on their way; this
        // is the saved side, and it must not require the recorded
        // probe: a pre-1.0.90 entry carries a record and a file but
        // no probe, so `localFileURL` refuses it and it would
        // re-download on every tap. A record whose file is gone is
        // not saved — it re-downloads (Yingxia `forgetMissing`,
        // `:157-162`).
        if let store = downloadsStore,
           let saved = store.tracks.first(where: { $0.id == track.videoId }),
           FileManager.default.fileExists(atPath: store.fileURL(for: saved).path) {
            log("Already cached \(track.videoId), skipping download")
            return
        }
        queue.enqueue(track)
        log("Queued \(track.videoId) for download")
    }

    /// What a track resolves to for download (1.0.79): either a
    /// direct file, or an HLS playlist. The two used to be one URL
    /// with an `.hlsOnly` throw for the second — now the transfer
    /// dispatches on the kind.
    private enum DownloadSource {
        case file(url: URL, headers: [String: String])
        case hls(url: URL, headers: [String: String])

        /// The stored form, so a pause or a relaunch resumes
        /// against the same address — Yingxia `TransferPlan`
        /// (`Sources/TVCore/DownloadTransfer.swift:3-4, 38-43`).
        var ref: DownloadSourceRef {
            switch self {
            case .file(let url, let headers): return DownloadSourceRef(url: url.absoluteString, headers: headers, isHLS: false)
            case .hls(let url, let headers): return DownloadSourceRef(url: url.absoluteString, headers: headers, isHLS: true)
            }
        }
    }

    /// The queue's byte transfer (1.0.76): resolve the track as the
    /// old one-shot `download()` did, then fetch it — a direct file
    /// streams into a `.part` file, an HLS playlist downloads as a
    /// folder (1.0.79). The queue deletes the part file once the
    /// finisher has adopted it (or failed to); an HLS folder stays —
    /// it is the saved song. Cancelling the task ends the transfer
    /// with `CancellationError` — that is how pausing and cancelling
    /// stop a transfer.
    ///
    /// (1.0.80) Resume and renewal, Yingxia `Transfer.run` and
    /// `renew` (`Sources/TVCore/DownloadTransfer.swift:110-141, 212-230`):
    /// a run prefers the address the last run resolved (stored in
    /// the queue item — Yingxia `plan.json`, `DownloadTransfer.swift:3-4`),
    /// so a pause or a relaunch resumes against the same address
    /// instead of resolving a new one (a re-resolve can return a
    /// different URL, and resuming a byte prefix against a different
    /// file would corrupt it). A fresh resolve stores its address
    /// for the next run. When a request answers 401/403/404/410 the
    /// link expired: the stored address is cleared, the track is
    /// resolved again, and the transfer continues from the bytes
    /// already down — up to 2 renewals, as Yingxia caps them
    /// (`:135`). The file/HLS transfer itself checks the fresh
    /// media is the same (Content-Range total, playlist text) and
    /// starts over when it is not. A renewal is not a failure: the
    /// row keeps showing its progress, it does not go to the failed
    /// list.
    private func downloadTransfer(item: PendingDownload, report: @escaping (Int64, Int64?) -> Void) async throws -> DownloadTransferResult {
        let track = item.track
        var renewals = 0
        var source = storedSource(for: track)
        while true {
            if source == nil {
                let fresh = try await downloadSource(for: track)
                downloadQueue?.setSource(fresh.source.ref, for: track.videoId)
                downloadQueue?.setCandidate(fresh.candidate, for: track.videoId)
                if let probe = fresh.probe { downloadQueue?.setProbe(probe, for: track.videoId) }
                source = fresh.source
            }
            do {
                switch source! {
                case .file(let url, let headers):
                    return try await downloadFile(
                        track: track, url: url, headers: headers,
                        expectedLength: downloadQueue?.item(id: track.videoId)?.expected,
                        report: report)
                case .hls(let url, let headers):
                    return try await downloadHLS(track: track, playlistURL: url, headers: headers, report: report)
                }
            } catch let error as PlaylistError where error.isExpiredLink {
                guard renewals < 2 else { throw error }
                renewals += 1
                downloadQueue?.clearSource(for: track.videoId)
                source = nil
            }
        }
    }

    /// The address a run resolved, as the queue stored it — nil
    /// until a run resolves, and after an expired link clears it.
    private func storedSource(for track: PlaylistTrack) -> DownloadSource? {
        guard let ref = downloadQueue?.item(id: track.videoId)?.source,
              let url = URL(string: ref.url) else { return nil }
        return ref.isHLS ? .hls(url: url, headers: ref.headers) : .file(url: url, headers: ref.headers)
    }

    /// Stream a direct file into a `.part` file in the downloads
    /// directory, resuming from the bytes already on disk — Yingxia
    /// `Transfer.fetch(file:)` (`Sources/TVCore/DownloadTransfer.swift:303-361`):
    /// a range request for the missing tail, `FileWriter` at the
    /// offset, finished ranges marked in the plan. Aloha fetches one
    /// sequential range instead of Yingxia's 4 MB chunks on 4
    /// connections (`:98`, `:100`) — the same resume semantics, one
    /// range. The part file is the plan: its size is the resume
    /// point, and the resolved address is stored in the queue item
    /// (`DownloadSourceRef`), so a pause or a relaunch asks the
    /// same address again.
    ///
    /// The response decides what happens next (`DownloadRangeDecision`,
    /// Yingxia `Receiver.accept`, `:388-404`): 206 continues the
    /// range — but only when the range starts where the part file
    /// ends and the file is the same length the part came from
    /// (Yingxia `renew`, `:212-230`); otherwise the part is dropped
    /// and the file starts over. A 200 to a range request, or a 416,
    /// means the server will not resume (`rangeLost`, `:80`) and
    /// also starts over. 401/403/404/410 throw `PlaylistError.httpStatus`
    /// so `downloadTransfer` resolves again. (1.0.79 and earlier did
    /// not check the status at all — a 403 body would have been
    /// saved as the audio file.)
    private func downloadFile(track: PlaylistTrack, url: URL, headers: [String: String], expectedLength: Int64?, report: @escaping (Int64, Int64?) -> Void) async throws -> DownloadTransferResult {
        guard let store = downloadsStore else { throw CancellationError() }
        let partURL = DownloadQueue.partURL(for: track.videoId, in: store.directory)
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        // A stale HLS folder for this track — an earlier run
        // resolved it as a playlist — is not this download's file.
        // Clear it, but only when the track is not already saved:
        // a saved HLS song's folder must never be touched here.
        if !store.tracks.contains(where: { $0.id == track.videoId }) {
            try? FileManager.default.removeItem(at: DownloadQueue.folderURL(for: track.videoId, in: store.directory))
        }
        let offset = (try? FileManager.default.attributesOfItem(atPath: partURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        var request = URLRequest(url: url)
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        if offset > 0 {
            request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
        }
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw PlaylistError.httpStatus(0) }
        switch DownloadRangeDecision.decide(statusCode: http.statusCode, requestedRange: offset > 0) {
        case .proceed:
            if offset > 0 {
                let total = DownloadRangeDecision.total(fromContentRange: http.value(forHTTPHeaderField: "Content-Range"))
                let start = DownloadRangeDecision.start(fromContentRange: http.value(forHTTPHeaderField: "Content-Range"))
                guard start == offset, expectedLength == nil || total == expectedLength else {
                    // Not the same file the part came from: start
                    // over (Yingxia `renew` — media differs).
                    try? FileManager.default.removeItem(at: partURL)
                    return try await downloadFile(track: track, url: url, headers: headers, expectedLength: expectedLength, report: report)
                }
                // The meter starts where the part ends, so the row
                // does not drop back to zero on a resume.
                report(offset, total ?? expectedLength)
                return try await streamFileBytes(bytes, into: partURL, from: offset, expected: total ?? expectedLength, mimeType: http.mimeType, report: report)
            }
            let expected: Int64? = http.expectedContentLength > 0 ? http.expectedContentLength : nil
            return try await streamFileBytes(bytes, into: partURL, from: 0, expected: expected, mimeType: http.mimeType, report: report)
        case .restart:
            try? FileManager.default.removeItem(at: partURL)
            return try await downloadFile(track: track, url: url, headers: headers, expectedLength: expectedLength, report: report)
        case .expired(let status):
            throw PlaylistError.httpStatus(status)
        case .http(let status):
            throw PlaylistError.httpStatus(status)
        }
    }

    /// Streams `bytes` into `partURL`, appending at `offset` when
    /// resuming — the streaming half of `downloadFile`, split out so
    /// the response decision above stays readable. The 64 KB
    /// buffering is the 1.0.76 transfer, unchanged.
    private func streamFileBytes(_ bytes: URLSession.AsyncBytes, into partURL: URL, from offset: Int64, expected: Int64?, mimeType: String?, report: @escaping (Int64, Int64?) -> Void) async throws -> DownloadTransferResult {
        if !FileManager.default.fileExists(atPath: partURL.path) {
            _ = FileManager.default.createFile(atPath: partURL.path, contents: nil)
        }
        guard let handle = FileHandle(forWritingAtPath: partURL.path) else {
            throw URLError(.cannotWriteToFile)
        }
        defer { try? handle.close() }
        if offset > 0 { try handle.seekToEnd() }
        var buffer = Data()
        buffer.reserveCapacity(64 * 1024)
        var received = offset
        for try await byte in bytes {
            buffer.append(byte)
            if buffer.count >= 64 * 1024 {
                try handle.write(contentsOf: buffer)
                received += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                report(received, expected)
            }
        }
        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
            received += Int64(buffer.count)
            report(received, expected)
        }
        return DownloadTransferResult(fileURL: partURL, mimeType: mimeType)
    }

    /// Cache an HLS song (1.0.79) — Yingxia `Transfer.prepareHLS`
    /// + `fetch(.hls)` + `finish(.hls)`
    /// (`Sources/TVCore/DownloadTransfer.swift:196, 269, 419`):
    /// follow the master up to 3 levels, take the best variant by
    /// bandwidth, localize the media playlist to files under
    /// `parts/`, download the parts four at a time (skipping the
    /// ones already on disk, so a retry resumes where the last run
    /// stopped), and write the localized playlist as `index.m3u8`.
    /// The folder is the result (`media: "index.m3u8"`) — the queue
    /// keeps it and the store records it. Progress reports bytes
    /// landed, with no expected total — Yingxia's `TransferPlan`
    /// has no `expected` for HLS, so the downloads row shows its
    /// "caching" text and a sliver ring, as for any unknown-size
    /// download. A live playlist or a protected one fails with a
    /// translated reason.
    ///
    /// (1.0.80) Renewal and resume, Yingxia `renew`
    /// (`DownloadTransfer.swift:212-230`): the localized playlist
    /// text is stored in the queue item (`TransferPlan.playlist`,
    /// `:43`) as soon as it is written, so a renewal — or a
    /// relaunch — can tell whether the fresh playlist is the same
    /// media: equal keeps the parts already down and fetches only
    /// the missing ones; different deletes `parts/` and starts
    /// over, because the old parts belong to other segments. The
    /// progress counter starts at the bytes already on disk, so a
    /// resume does not drop the row's count back to zero. A part
    /// that fails 401/403/404/410 throws `PlaylistError.httpStatus`
    /// (see `fetchHLSPart`), so `downloadTransfer` resolves the
    /// track again and this function runs again against the new
    /// playlist — the parts already down are kept when the playlist
    /// matches. A stale `.part` file for this track (an earlier run
    /// resolved it as a file) is cleared at the start.
    private func downloadHLS(track: PlaylistTrack, playlistURL: URL, headers: [String: String], report: @escaping (Int64, Int64?) -> Void) async throws -> DownloadTransferResult {
        guard let store = downloadsStore else { throw CancellationError() }
        let folder = DownloadQueue.folderURL(for: track.videoId, in: store.directory)
        let partsFolder = folder.appendingPathComponent("parts", isDirectory: true)
        try FileManager.default.createDirectory(at: partsFolder, withIntermediateDirectories: true)
        // A stale `.part` file for this track is not this
        // download's folder — clear it (a `.part` file is never a
        // saved song, so this cannot touch one).
        try? FileManager.default.removeItem(at: DownloadQueue.partURL(for: track.videoId, in: store.directory))

        // A master playlist: take the best variant (by bandwidth),
        // which may itself be a master — Yingxia `prepareHLS`
        // (`DownloadTransfer.swift:196`).
        var (text, base) = try await Self.fetchHLSPlaylist(url: playlistURL, headers: headers)
        for _ in 0..<3 {
            guard let best = HLSPlaylist.variants(text, baseURL: base).max(by: { $0.bandwidth < $1.bandwidth }) else { break }
            (text, base) = try await Self.fetchHLSPlaylist(url: best.url, headers: headers)
        }
        let localized: HLSPlaylist.LocalizedPlaylist
        do {
            localized = try HLSPlaylist.localize(text, baseURL: base)
        } catch let error as HLSError {
            throw DownloadFailure(hlsError: error)
        }
        // Same media or not — Yingxia `renew`
        // (`DownloadTransfer.swift:212-230`): the stored playlist
        // text is the last run's; a different fresh playlist means
        // the old parts belong to other segments, so they go.
        // The new text is stored at once, so a later renewal (or a
        // relaunch) compares against this run's playlist, not the
        // previous run's.
        if let previous = downloadQueue?.item(id: track.videoId)?.hlsPlaylist,
           localized.text != previous {
            try? FileManager.default.removeItem(at: partsFolder)
            try FileManager.default.createDirectory(at: partsFolder, withIntermediateDirectories: true)
        }
        downloadQueue?.setHLSPlaylist(localized.text, for: track.videoId)

        // Only the parts missing on disk, four at a time — Yingxia
        // `fetch(.hls)` (`DownloadTransfer.swift:269`). The
        // workers only touch Sendable counters; progress is
        // reported from here, since the queue's `report` touches
        // MainActor state. The queue ticks once a second anyway,
        // so a half-second poll is plenty.
        let pending = localized.parts.filter { part in
            !FileManager.default.fileExists(atPath: folder.appendingPathComponent(part.name).path)
        }
        let received = HLSByteCounter()
        // The parts already on disk count from the start, so a
        // resume does not drop the row's byte count back to zero.
        for part in localized.parts where !pending.contains(where: { $0.name == part.name }) {
            if let size = try? folder.appendingPathComponent(part.name).resourceValues(forKeys: [.fileSizeKey]).fileSize {
                _ = received.add(Int64(size))
            }
        }
        report(received.total(), nil)
        let progress = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                if !Task.isCancelled { report(received.total(), nil) }
            }
        }
        defer { progress.cancel() }
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                let workQueue = HLSWorkQueue(parts: pending)
                for _ in 0..<min(4, pending.count) {
                    group.addTask {
                        while let part = workQueue.next() {
                            try Task.checkCancellation()
                            let data = try await Self.fetchHLSPart(part, headers: headers)
                            try data.write(to: folder.appendingPathComponent(part.name), options: .atomic)
                            _ = received.add(Int64(data.count))
                        }
                    }
                }
                try await group.waitForAll()
            }
        } catch {
            report(received.total(), nil)
            throw error
        }
        report(received.total(), nil)

        // The localized playlist, beside its parts — Yingxia
        // `finish(.hls)` (`DownloadTransfer.swift:419`).
        try Data(localized.text.utf8).write(
            to: folder.appendingPathComponent("index.m3u8"), options: .atomic)
        return DownloadTransferResult(fileURL: folder, mimeType: nil, media: "index.m3u8")
    }

    /// Fetch one playlist, checking it really is one — Yingxia
    /// `prepareHLS` (`DownloadTransfer.swift:196-208`, fresh pull
    /// of 36053c0): an expired link answers HTML, not `#EXTM3U`,
    /// and that is `.notMedia`, not a live stream (`:203`).
    /// Returns the text and the final address
    /// (after redirects) as the base for relative segment URLs.
    private static func fetchHLSPlaylist(url: URL, headers: [String: String]) async throws -> (text: String, base: URL) {
        var request = URLRequest(url: url)
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        let (data, response) = try await URLSession.shared.fetchData(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw PlaylistError.httpStatus(http.statusCode)
        }
        guard HLSPlaylist.isPlaylist(data) else { throw DownloadFailure.hlsNotMedia }
        return (String(decoding: data, as: UTF8.self), response.url ?? url)
    }

    /// Fetch one part, retrying network failures — Yingxia `get`
    /// (`DownloadTransfer.swift:707-755`): up to 3 attempts, a
    /// `2s × attempt` pause between them. A byte range becomes a
    /// `Range` header, and the whole range is saved as one file.
    /// The transport-stream sniff runs on TS parts (`fetch(.hls)`,
    /// `:563-565`). A refused link (401/403/404/410) is not
    /// retried — the link is dead, not the network; other HTTP
    /// errors and network failures are, and after the last attempt
    /// the failure is thrown, so the queue's failed row names it.
    private static func fetchHLSPart(_ part: HLSPlaylist.Part, headers: [String: String]) async throws -> Data {
        var failure: Error = PlaylistError.networkFailure("No response")
        for attempt in 0..<3 {
            if attempt > 0 { try await Task.sleep(for: .seconds(2 * attempt)) }
            do {
                var request = URLRequest(url: part.url)
                for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
                if let range = part.range {
                    request.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range")
                }
                let (data, response) = try await URLSession.shared.fetchData(for: request)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    if [401, 403, 404, 410].contains(http.statusCode) { throw PlaylistError.httpStatus(http.statusCode) }
                    failure = PlaylistError.httpStatus(http.statusCode)
                    continue
                }
                return part.transportStream ? HLSPlaylist.transportStream(data) : data
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch let error as PlaylistError {
                // Only a refused link is final (Yingxia `get`
                // throws a non-retriable `expired` at once); any
                // other failure is retried below.
                if case .httpStatus = error { throw error }
                failure = error
            } catch {
                failure = error
            }
        }
        throw failure
    }

    private enum DownloadFailure: Error, LocalizedError {
        /// The playlist is still live (no `#EXT-X-ENDLIST`).
        case hlsLive
        /// SAMPLE-AES / FairPlay, or a non-http(s) address.
        case hlsProtected
        /// The fetched text is not a playlist at all.
        case hlsNotMedia

        init(hlsError: HLSError) {
            switch hlsError {
            case .live: self = .hlsLive
            case .protected: self = .hlsProtected
            case .notMedia: self = .hlsNotMedia
            }
        }

        /// The failure text the queue's row shows:
        /// `localizedDescription` is what the queue stores
        /// (`DownloadQueue.fail`).
        var errorDescription: String? {
            switch self {
            case .hlsLive: return L.string("download.hlsLive")
            case .hlsProtected: return L.string("download.hlsProtected")
            case .hlsNotMedia: return L.string("download.hlsNotMedia")
            }
        }
    }

    /// What a track resolves to for download, with the request
    /// headers its channel needs (Migu's referer, Nianxin's user
    /// agent). A progressive file is a file; an HLS-only
    /// resolution is a playlist, downloaded as a folder (1.0.79).
    /// Resolve a track to its download address AND the winning
    /// candidate — Yingxia `resolve`
    /// (`Sources/TVCore/MusicDownloads.swift:242-250`): the
    /// selection's candidate is recorded with the download
    /// (`:247`). The candidate travels on the queue item (see
    /// `downloadTransfer`) to the finisher, which stores it
    /// with the song. A YouTube/Spotify direct download records
    /// a candidate with no platform (`MusicPlatform` has no
    /// youtube case) and provider `"youtube"`.
    private func downloadSource(for track: PlaylistTrack) async throws -> (source: DownloadSource, candidate: DownloadCandidate, probe: MusicProbeResult?) {
        // (1.0.93) Own tracks never go through the catalog
        // resolver here either (plan §5.6): a server song caches
        // its stream at original quality
        // (`MusicServerLibrary.selection(download:)`), and a
        // local file cannot be cached at all
        // (`MusicOwnLibraries.swift:66-67`, 65b207d) — its
        // selection with `download: true` is nil, so the
        // transfer fails instead of caching a wrong song.
        if track.isOwn {
            guard let stream = try await MusicOwnPlayback.selection(for: track, download: true) else {
                throw SourceError.noResource
            }
            let source = try await sniffDownloadSource(url: stream.url, headers: stream.headers)
            let candidate = DownloadCandidate(platform: .server,
                                              songID: track.catalogIDs?[.server] ?? "",
                                              provider: stream.upstream ?? "server")
            // An own selection carries no probe (its stream is a
            // bare address from the server or folder), so the
            // finisher records the head sniff alone.
            return (source, candidate, nil)
        }
        switch track.effectiveSource {
        case .youtube, .spotify:
            let videoId = try await youTubeVideoID(for: track)
            let media = try await client.resolveMedia(videoId: videoId, preferHighQuality: preferHighQuality)
            let candidate = DownloadCandidate(platform: nil, songID: videoId, provider: "youtube")
            // The progressive file first; otherwise the HLS audio
            // playlist itself — the default audio rendition of the
            // master, not the master: following the master would
            // pick the best *video* variant.
            if let progressive = media.progressiveAudioURL { return (.file(url: progressive, headers: [:]), candidate, nil) }
            if case .progressive(let url, _) = media.audio { return (.file(url: url, headers: [:]), candidate, nil) }
            if case .hls(let url) = media.audio { return (.hls(url: url, headers: [:]), candidate, nil) }
            throw PlaylistError.noAudioFormat
        case .qq, .netease, .kuwo, .migu, .ext:
            // (1.0.100) LX sources asked and nothing to play —
            // Yingxia `resolve` (`Sources/TVCore/MusicDownloads.swift:242-262`,
            // #5175) catches `noChannels` where the resolver has
            // channels and throws `NoSourceCouldPlay` ("No LX Music
            // source could play it.") instead of the generic "none
            // of your subscriptions lists music channels", which
            // sent listeners looking for a subscription. The
            // generic `noChannels` stays when there is nothing to
            // ask at all (no subscription, no LX source, no
            // extension).
            let resolved: ResolvedSource
            do {
                resolved = try await resolveSourcedTrack(track)
            } catch SourceError.noChannels where resolverHasProviders {
                throw SourceError.noSourceCouldPlay
            }
            let stream = resolved.stream
            let source = try await sniffDownloadSource(url: stream.url, headers: stream.headers)
            return (source, resolved.candidate, resolved.probe)
        }
    }

    /// What a resolved non-YouTube address IS, from its content
    /// (1.0.89) — Yingxia `Transfer.prepare`
    /// (`Sources/TVCore/DownloadTransfer.swift:152-179`, baseline
    /// 36053c0): fetch the first 64 KB (`range: 0...65_535,
    /// limit: 65_536`, `:161`); `#EXTM3U` → HLS (`:163`);
    /// MIME `text/html` or `application/json` → `.notMedia`
    /// (`:173`). The decision is the Core pure function
    /// `MusicProber.classifyDownloadHead` — the URL string is
    /// not consulted at all (the old code classified by
    /// `.m3u8` in the URL, so a signed QQ/NetEase/LX address
    /// whose content is a playlist was saved as a `.m4a` file
    /// of playlist text). The head fetch reads at most 64 KB
    /// and stops (`URLSession.bytes`, as `downloadFile` does):
    /// a 200 answer without range support is read only to the
    /// cap, never to the end of the file. A refused link
    /// (401/403/404/410) throws `PlaylistError.httpStatus`, so
    /// `downloadTransfer` renews it like any expired link;
    /// any other non-2xx throws the same way. A not-media
    /// answer throws `DownloadFailure.hlsNotMedia` — the row
    /// shows the download's not-media text and the run does
    /// NOT renew, exactly Yingxia's `prepare`: only `expired`
    /// renews (`DownloadTransfer.swift:132-138`). Stored
    /// addresses from before the sniff existed are NOT
    /// re-sniffed here: the reverted 1.0.88 re-sniffed them in
    /// `downloadTransfer`, an extra round-trip that could fail
    /// downloads that used to work — out of scope for this
    /// version; a stored address is re-resolved fresh once its
    /// link expires, and the fresh resolve IS sniffed.
    private func sniffDownloadSource(url: URL, headers: [String: String]) async throws -> DownloadSource {
        var request = URLRequest(url: url)
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        request.setValue("bytes=0-65535", forHTTPHeaderField: "Range")
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw PlaylistError.httpStatus(0) }
        guard (200..<300).contains(http.statusCode) else { throw PlaylistError.httpStatus(http.statusCode) }
        var head = Data()
        head.reserveCapacity(65536)
        for try await byte in bytes {
            head.append(byte)
            if head.count >= 65536 { break }
        }
        switch MusicProber.classifyDownloadHead(head, mimeType: http.mimeType) {
        case .file: return .file(url: url, headers: headers)
        case .hls: return .hls(url: url, headers: headers)
        case .notMedia: throw DownloadFailure.hlsNotMedia
        }
    }

    /// The first bytes of a finished transfer file, for the
    /// download-time sniff in `onFinished` — Yingxia `prepare`
    /// reads the head the same way (`DownloadTransfer.swift:161`,
    /// 64 KB cap). Empty when the file cannot be read; the
    /// finisher then records an unplaced probe, and the song
    /// plays from the network until it is downloaded again.
    private static func transferHead(of url: URL) -> Data {
        guard let handle = FileHandle(forReadingAtPath: url.path) else { return Data() }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 65536)) ?? Data()
    }

    /// Starts the background task that keeps downloads going after
    /// the app backgrounds — Yingxia `MusicDownloadLibrary.onStart`
    /// (`Sources/TVCore/MusicDownloads.swift:64-65`): "Called each
    /// time a download starts running. The iOS app uses it to keep
    /// downloads going in the background." One task covers all
    /// running downloads; it ends when the queue empties, when the
    /// app foregrounds, or when the system ends it — then the queue
    /// suspends, keeping its partials (`suspend`, `:187-189`), so
    /// foregrounding resumes from the breakpoint. A no-op when a
    /// task is already active or nothing is on its way.
    private func beginDownloadBackgroundTask() {
        guard downloadBackgroundTask == .invalid else { return }
        guard !(downloadQueue?.pending.isEmpty ?? true) else { return }
        downloadBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Aloha downloads") { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                self.downloadQueue?.suspend()
                self.endDownloadBackgroundTask()
            }
        }
    }

    /// Ends the downloads background task, if one is active. Called
    /// when the queue empties, when the app foregrounds, and when
    /// the system ends the task (after suspending the queue).
    private func endDownloadBackgroundTask() {
        guard downloadBackgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(downloadBackgroundTask)
        downloadBackgroundTask = .invalid
    }

    /// Play a downloaded local file (1.0.9): the file URL becomes
    /// the current track's source on the same AVPlayer chain. The
    /// track joins (or jumps inside) the queue so next / previous
    /// keep working; a failure reports `play.error`.
    public func playLocalFile(url: URL, track: PlaylistTrack) {
        guard downloadsStore != nil else {
            errorKey = "download.notReady"
            return
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            errorKey = "play.error"
            return
        }
        // (1.0.77) The outgoing track's position, before anything
        // changes — the `stageCurrentTrack` order (`playCurrent`
        // stages it; this path does not stage).
        recordHistoryPosition()
        configureAudioSession()
        if let queue, let index = queue.tracks.firstIndex(where: { $0.videoId == track.videoId }) {
            var copy = queue
            _ = copy.jump(to: index)
            self.queue = copy
        } else {
            self.queue = PlaybackQueue(tracks: [track], startIndex: 0)
        }
        detachedTrack = nil
        dropPrepared()
        currentTrack = track
        errorKey = nil
        isResolving = false
        hasSynthesizedEnd = false
        endStallTask?.cancel()
        endStallTask = nil
        wasWaitingAtEnd = false
        recordedPlay = false
        resolvedMedia = nil
        resolvedChannelLabel = nil
        currentResolved = nil
        currentResolvedStream = nil
        // (1.0.104, G17) The recorded probe, when this file is the
        // track's saved download: duration and degraded from it,
        // as `startLocalFile` does. A bare URL with no record keeps
        // the catalog duration and no degraded flag.
        if let selection = localSelection(for: track), selection.url == url {
            currentProbe = selection.probe.probeResult()
            let settings = settingsStore?.settings ?? PluginSettings()
            currentDegraded = MusicQualityPreference.from(settings.audioQuality).wantsLossless && !selection.probe.isLossless
            trustedDuration = selection.probe.duration ?? track.durationSeconds
        } else {
            currentProbe = nil
            currentDegraded = false
            trustedDuration = track.durationSeconds
        }
        videoOpenGeneration += 1
        videoPresented = false
        mvMedia = nil
        foundMusicVideoTrackId = nil
        foundMusicVideoMedia = nil
        audioItemBeforeVideo = nil
        Task { await lyricsStore?.load(for: track) }
        Task { await refreshLikedState() }
        // (1.0.89) Mount with start detection, like the network
        // branches: a dead cached file must fail loudly instead
        // of faking "playing". This path never stages a run
        // (`playCurrent` does that), so the current generation
        // is the run — the guards pass until a newer load bumps
        // it. Drop the outgoing item's watch / KVO first: a
        // stale watchdog armed on the old item's clock would
        // otherwise fire on this item (its guard only checks
        // the generation, which this path never bumps).
        cancelStartWatch()
        itemStatusObservation = nil
        dropIncoming()
        endTail(quick: true)
        let item = AVPlayerItem(url: url)
        observeItemStatus(item, run: playGeneration)
        let deferred = attachSound(to: item, track: track, duration: trustedDuration, url: url, run: playGeneration)
        player.replaceCurrentItem(with: item)
        currentTime = 0
        duration = trustedDuration ?? 0
        if !deferred { player.play() }
        armStartWatch(run: playGeneration)
        isPlaying = true
        resumeIfNeeded(for: track)
        updateNowPlaying()
        fetchArtwork(for: track)
        log("Playing local file for \(track.videoId)")
    }

    /// The saved file for a track, when it is on this device
    /// (1.0.77) — the store's `localFileURL(for:)`, Yingxia
    /// `MusicDownloadLibrary.localSelection(for:)` (`Sources/TVCore/MusicDownloads.swift:299-306`).
    private func localFileURL(for track: PlaylistTrack) -> URL? {
        downloadsStore?.localFileURL(for: track)
    }

    /// The saved file as the song's channel, when it is on this
    /// device (1.0.104, G17): the full local selection — file,
    /// candidate and probe — from the store's `localSelection(for:)`.
    private func localSelection(for track: PlaylistTrack) -> (url: URL, candidate: DownloadCandidate, probe: DownloadProbe)? {
        downloadsStore?.localSelection(for: track)
    }

    /// The current track's own lyric, when it was fetched for
    /// this track (1.0.93): the panel's `savedLyrics` baseline
    /// (see `playCurrent`). The key check keeps a stale fetch
    /// from serving the wrong track after a fast track change.
    private func ownLyrics(for track: PlaylistTrack) -> Lyrics? {
        guard let key = ownLyricsKey, key == LyricsMirrorStore.trackKey(track) else { return nil }
        return ownLyricsValue
    }

    /// Save a finished download's lyric and cover beside it
    /// (1.0.81) — Yingxia `MusicDownloads.start`
    /// (`Sources/TVCore/MusicDownloads.swift:222-227`): the lyric
    /// goes to `lyrics.json` in the song's folder (or the
    /// sidecar beside a single file) and the cover to the shared
    /// artwork file. Both are extras: a fetch that finds nothing
    /// or fails only logs, and the song stays saved without
    /// them. The lyric fetch is the playback loader itself
    /// (`LyricsStore.fetchLyrics`), so the saved lyric is the
    /// one the panel would have shown.
    private func saveDownloadExtras(for track: PlaylistTrack, saved: DownloadedTrack) async {
        guard let store = downloadsStore else { return }
        // (1.0.93) An own track's lyric comes from where the song
        // lives first (Yingxia `loadLyrics`,
        // `App/MusicPlaybackSession.swift:1139`): the server's
        // lyric for a cached server song, before the catalog
        // lookup by title and artist. A local song is never
        // downloaded, so this branch never fires for one.
        if let lyrics = await MusicOwnPlayback.lyrics(for: track) {
            store.saveLyrics(lyrics, for: saved)
        } else if let lyrics = await lyricsStore?.fetchLyrics(for: track) {
            store.saveLyrics(lyrics, for: saved)
        }
        if let coverURL = track.coverURL {
            // (1.0.100) An own address (`yingxia-music://`) cannot
            // be fetched by plain URLSession — Yingxia `saveArtwork`
            // (`Sources/TVCore/MusicDownloads.swift:338-345`)
            // fetches it through `MusicOwnArtwork.data(for:)` when
            // handled, and the network otherwise. Without this a
            // cached own-server song kept its placeholder cover.
            if MusicOwnArtwork.handles(coverURL) {
                if let data = await MusicOwnArtwork.data(for: coverURL) {
                    store.saveArtwork(data, for: coverURL)
                }
            } else if let (data, _) = try? await URLSession.shared.data(from: coverURL) {
                store.saveArtwork(data, for: coverURL)
            }
        }
    }

    /// The saved cover file for a track, when it is on this
    /// device — the artwork loader's first look, before the
    /// network (Yingxia `PosterLoader`,
    /// `App/GlassKit.swift:1471`).
    public func localCoverURL(for track: PlaylistTrack) -> URL? {
        downloadsStore?.localArtworkURL(for: track)
    }

    /// The cover to show for a track: the saved file when this
    /// track is cached, else the listing's remote URL — same
    /// Yingxia rule as `localCoverURL(for:)`.
    public func coverURL(for track: PlaylistTrack) -> URL? {
        if let local = localCoverURL(for: track) { return local }
        return track.coverURL
    }

    /// The current track's cover, same rule — for the player
    /// UI's cover loads (skins, average colour, glass scene).
    public var currentCoverURL: URL? {
        guard let track = currentTrack else { return nil }
        return coverURL(for: track)
    }

    /// The current track's saved cover file, when it is cached
    /// — for the player UI's `SavedCoverImage` sites, which
    /// need the local file apart from the remote URL.
    public var currentLocalCoverURL: URL? {
        guard let track = currentTrack else { return nil }
        return localCoverURL(for: track)
    }

    /// Start a downloaded file for the queue's current track
    /// (1.0.77): the `playLocalFile` tail, without its queue
    /// handling — the queue is already the whole table (or whatever
    /// the listener was playing), and `playCurrent` staged the
    /// track. Mirrors the network branches' success tail: play,
    /// resume position, Now Playing, artwork. No channel lookup,
    /// no preparation of the next track's stream — the next song
    /// takes this same branch when it is saved too
    /// (`prepareNextIfDue` skips saved tracks). Recently Played
    /// is recorded by the tick on first `.playing` (G14).
    ///
    /// (1.0.89) Mounts with start detection, like the network
    /// branches: status KVO + 10 s start watchdog on the local
    /// item, so a dead cached file fails loudly (and its
    /// one-time re-resolve falls through to the network, because
    /// the probe in `localFileURL` refuses the dead file on the
    /// retry) instead of faking "playing" forever. Only this
    /// local tail changes — the two network tails are left
    /// byte-identical (no shared mount helper: the reverted
    /// 1.0.88 routed all three tails through one shared helper
    /// and is a prime suspect for its breakage).
    /// Play a downloaded song from its file (1.0.104, G17): the
    /// full local selection — file plus the candidate and probe
    /// recorded at download time. Yingxia
    /// `MusicDownloadLibrary.localSelection(for:)`
    /// (`MusicDownloads.swift:315-320`) returns a full
    /// `MusicPlaybackSelection` with candidate + probe, and
    /// `start` takes the duration from the probe
    /// (`MusicPlaybackSession.swift:895`: `duration =
    /// selection.probe.duration ?? track.duration`); the degraded
    /// flag comes from the probe the same way as for a channel
    /// stream. History moves to the tick (G14).
    private func startLocalFile(selection: (url: URL, candidate: DownloadCandidate, probe: DownloadProbe), track: PlaylistTrack, resumePosition: Double? = nil, run: Int) {
        detachedTrack = nil
        dropPrepared()
        consecutiveFailures = 0
        resolvedMedia = nil
        resolvedChannelLabel = nil
        currentResolved = nil
        currentResolvedStream = nil
        currentProbe = selection.probe.probeResult()
        let settings = settingsStore?.settings ?? PluginSettings()
        currentDegraded = MusicQualityPreference.from(settings.audioQuality).wantsLossless && !selection.probe.isLossless
        trustedDuration = selection.probe.duration ?? track.durationSeconds
        let item = AVPlayerItem(url: selection.url)
        observeItemStatus(item, run: run)
        let deferred = attachSound(to: item, track: track, duration: trustedDuration, url: selection.url, run: run)
        player.replaceCurrentItem(with: item)
        currentTime = 0
        duration = trustedDuration ?? 0
        if !deferred { player.play() }
        armStartWatch(run: run)
        isPlaying = true
        resumeIfNeeded(for: track, at: resumePosition)
        updateNowPlaying()
        fetchArtwork(for: track)
        log("Playing local file for \(track.videoId)")
    }

    /// Arm (or clear) the sleep timer (1.0.9): `minutes` counts
    /// down in seconds; at zero the player stops and the timer
    /// clears itself. `nil` (or 0) cancels a running timer — and
    /// any "End of Song" mode. Durations are Yingxia's
    /// (`SleepTimer.swift:22-23`): 15/30/45/60/90 minutes.
    public func setSleepTimer(minutes: Int?) {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepEndsWithItem = false
        guard let minutes, minutes > 0 else {
            sleepTimerRemaining = nil
            sleepTimerMinutes = nil
            sleepTimerDeadline = nil
            return
        }
        sleepTimerRemaining = minutes * 60
        sleepTimerMinutes = minutes
        sleepTimerDeadline = Date().addingTimeInterval(Double(minutes) * 60)
        sleepTimerTask = Task {
            while let remaining = sleepTimerRemaining, remaining > 0 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                sleepTimerRemaining = remaining - 1
            }
            guard !Task.isCancelled else { return }
            sleepTimerRemaining = nil
            stop()
        }
    }

    /// "End of Song" sleep mode (1.0.42, Yingxia
    /// `SleepTimer.endsWithItem`, `SleepTimer.swift:22-23,
    /// 128-175`): when the current song ends, cue the next song
    /// and stop there — the listener wakes to the next track at
    /// its start, never mid-song. Cancels any countdown timer.
    public func setSleepTimerEndOfSong() {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepTimerRemaining = nil
        sleepTimerMinutes = nil
        sleepTimerDeadline = nil
        sleepEndsWithItem = true
    }

    /// Like or unlike the current track (Now Playing's more menu).
    /// No-ops with no current track.
    public func toggleLikeCurrentTrack() {
        guard let track = currentTrack else { return }
        Task {
            if let updated = try? await favoritesStore?.toggle(track: track) {
                isCurrentTrackLiked = updated.1
                onFavoritesChanged?()
            }
        }
    }

    /// Re-read whether the current track is liked (after the home
    /// view model toggled it from a row menu).
    public func refreshLikedState() async {
        guard let track = currentTrack else {
            isCurrentTrackLiked = false
            return
        }
        isCurrentTrackLiked = await favoritesStore?.isLiked(track: track) ?? false
    }

    // MARK: - Internals

    /// Synchronously stage the queue's current track (1.0.64):
    /// record the outgoing track's position, claim this load's
    /// run, configure audio, and publish the new current track —
    /// all in the caller's transaction, with nothing awaited.
    /// Yingxia does the same shape: `play(_ queue:)` sets
    /// `self.queue` synchronously in the tap
    /// (`MusicPlaybackSession.swift:900-932`, `:918/:924`) and
    /// the track is a computed property of the queue (`:57`), so
    /// the Continue card leaving and the mini bar appearing are
    /// one view update with the tap; only the stream lookup runs
    /// later (`loadCurrent`). Aloha's `currentTrack` is stored
    /// state, so the tap has to publish it here — leaving it to
    /// the async load put the card and
    /// the strip in two different transactions, which is what
    /// blanked the page (1.0.61/1.0.62 chased the jump with a
    /// `.scrollPosition` anchor instead; the jump is Yingxia's
    /// too — only the blank is the bug — and the anchor raced
    /// the layout, so it is gone). Returns the claimed run, or
    /// nil when the queue has no track. The order below is
    /// `playCurrent`'s old prologue, unchanged: the outgoing
    /// position is recorded before anything changes (it reads
    /// `currentCollection` / `currentSavedPlaylist` /
    /// `currentTrack`, which still describe the outgoing track
    /// here), and the generation claim is what `stop()` (1.0.58)
    /// invalidates.
    private func stageCurrentTrack() -> Int? {
        recordHistoryPosition()
        // (1.0.106) A new load drops the incoming crossfade song
        // and ends any fading tail — unless this load IS the
        // crossfade's advance, which takes the incoming song
        // over in `playCurrent` (Yingxia `loadCurrent` /
        // `takeIncoming`, `MusicPlaybackSession.swift:800-820`).
        if crossfadeHandoffPending {
            crossfadeHandoffPending = false
        } else {
            dropIncoming()
            endTail(quick: true)
        }
        guard let track = queue?.currentTrack else { return nil }
        playGeneration += 1
        let run = playGeneration
        configureAudioSession()
        currentTrack = track
        currentCollection = queue?.collection
        currentSavedPlaylist = queue?.savedPlaylist
        return run
    }

    private func playCurrent(resumePosition: Double? = nil, budgetRetriesUsed: Int = 0) async {
        // (1.0.64) The load's run comes from the synchronous
        // staging in the tap (`play()`), or is staged here when
        // this load was launched from anywhere else (Next /
        // Previous / shuffle / resume): the prologue runs exactly
        // once per load either way. A staged run is only valid
        // while nothing has bumped the generation since — a stop,
        // or a newer tap, already claimed past it, so this load
        // was cancelled before it started: abandon before
        // touching the player, so a stopped track can never
        // restart from its own pending Task.
        let run: Int
        if let staged = stagedRun {
            stagedRun = nil
            guard staged == playGeneration else { return }
            run = staged
        } else if let fresh = stageCurrentTrack() {
            run = fresh
        } else {
            return
        }
        guard let track = queue?.currentTrack else { return }
        // The queue may have moved between the synchronous
        // staging and this Task starting (a second tap, Next):
        // the load resolves the queue's current track, so publish
        // it when it differs from the staged one.
        if currentTrack?.videoId != track.videoId {
            currentTrack = track
            currentCollection = queue?.collection
            currentSavedPlaylist = queue?.savedPlaylist
        }
        // Lyrics follow the track (Phase 4): the panel displays
        // whatever this loads, or nothing when there is no lyric.
        // (1.0.93) An own track's lyric comes from where the song
        // lives first — Yingxia `loadLyrics`
        // (`App/MusicPlaybackSession.swift:1139`): the server's
        // lyric, or the file's sibling `.lrc` / tags, before any
        // catalog lookup by title and artist. It is fetched here
        // and stashed for the panel's `savedLyrics` baseline, so
        // it shows at once; (1.0.100) the baseline now wins
        // outright — `LyricsStore.load` skips the catalog lookup
        // when a saved/own lyric exists, so the keyword search
        // can no longer replace it (only a mirrored lyric or a
        // fresh online TTML lyric may).
        Task {
            if track.isOwn, let own = await MusicOwnPlayback.lyrics(for: track) {
                ownLyricsKey = LyricsMirrorStore.trackKey(track)
                ownLyricsValue = own
            }
            await lyricsStore?.load(for: track)
        }
        errorKey = nil
        isResolving = true
        hasSynthesizedEnd = false
        endStallTask?.cancel()
        endStallTask = nil
        wasWaitingAtEnd = false
        scrobbleSubmitted = false
        recordedPlay = false
        // A fresh load is a fresh stream: the previous track's
        // probe and channel stream (and any quality switch for
        // it) do not carry over, and recovery starts over.
        currentProbe = nil
        currentResolvedStream = nil
        currentResolved = nil
        currentDegraded = false
        recovery = MusicRecovery()
        qualityTask?.cancel()
        qualityTask = nil
        // (1.0.104, G16) A fresh load holds the background grace
        // until the song sounds, pauses, stops or fails; any
        // watchdog / status KVO from the outgoing item is dropped
        // before the next item is created.
        backgroundGrace.hold()
        cancelStartWatch()
        itemStatusObservation = nil
        // The liked flag follows the track (see toggleLikeCurrentTrack).
        Task { await refreshLikedState() }
        // Video is per-track and explicit: a track change closes
        // the video player (if open) and invalidates a pending
        // video open, so an old track's master URL can never be
        // swapped in under the new track.
        videoOpenGeneration += 1
        videoPresented = false
        mvMedia = nil
        foundMusicVideoTrackId = nil
        foundMusicVideoMedia = nil
        audioItemBeforeVideo = nil
        // (1.0.58) Only this run clears the spinner: a stale load
        // returning at a guard below must not clear a newer load's
        // spinner — and a plain stop clears it in `stop()` itself.
        defer { if playGeneration == run { isResolving = false } }
        // (1.0.106) The song already set on its own player for a
        // crossfade takes over; the one playing fades out under
        // it (Yingxia `loadCurrent` / `takeIncoming`,
        // `MusicPlaybackSession.swift:800-820`).
        if let handoff = takeIncoming(for: track.videoId, at: resumePosition) {
            startHandoff(handoff, track: track, run: run)
            return
        }
        // (1.0.77) A downloaded song plays from its file, with no
        // channel to find — Yingxia `loadCurrent`
        // (`App/MusicPlaybackSession.swift:784-790`):
        // `MusicDownloadLibrary.shared.localSelection(for: track)`,
        // checked before any channel lookup. The queue stays the
        // whole table, so the next song takes the same branch.
        if let selection = localSelection(for: track) {
            startLocalFile(selection: selection, track: track, resumePosition: resumePosition, run: run)
            return
        }
        // (1.0.90) No local file — the song may still be cached
        // as a dead file, or as an entry saved before 1.0.90
        // with no recorded candidate+probe: `localFileURL`
        // refuses both, so the tap falls through to the network
        // below and plays instead of fake-playing.
        // The dead file is deliberately NOT deleted here:
        // Yingxia has no such mechanism — `localSelection`
        // (`MusicDownloads.swift:299-306`) only refuses to
        // select a song without a recorded candidate+probe, and
        // `forgetMissing` (`:157-162`) only forgets entries
        // whose file is GONE. The entry stays on the cache page
        // until the user deletes it or re-downloads over it
        // (the missing probe makes `localFileURL` return nil, so
        // the re-download is no longer skipped as "already
        // cached"). A lazy tap-time delete was in the first
        // 1.0.89 draft and was removed: it was invented, with
        // no Yingxia source.
        do {
            // (1.0.93) An own track plays from where it lives —
            // Yingxia `loadCurrent`
            // (`App/MusicPlaybackSession.swift:840-850`): the
            // cached-download branch above already had its turn,
            // and the own branch runs BEFORE any network resolve —
            // own tracks never go through the catalog resolver.
            // `MusicOwnPlayback.selection` is the server's stream
            // at the quality for this network, or the local file
            // on disk; the mount is the sourced tail below (an
            // `AVURLAsset` mounts a file URL as well as a stream),
            // with the provider's own name as the channel label.
            if track.isOwn {
                let stream: ResolvedSourceStream
                if preparedFor == track.videoId, let ready = preparedOwnStream {
                    stream = ready
                    dropPrepared()
                } else if let found = try await MusicOwnPlayback.selection(for: track) {
                    stream = found
                } else {
                    throw SourceError.noResource
                }
                // (1.0.58) Same generation guard as the branches
                // below (Yingxia `loadCurrent`,
                // `MusicPlaybackSession.swift:906`): stopped or
                // superseded while resolving.
                guard playGeneration == run else { return }
                consecutiveFailures = 0
                resolvedMedia = nil
                resolvedChannelLabel = stream.upstream
                currentDegraded = false
                trustedDuration = track.durationSeconds
                let item = AVPlayerItem(asset: AVURLAsset(url: stream.url))
                // (1.0.86) Watch this item's status and arm the
                // start watchdog (see observeItemStatus /
                // armStartWatch): a resolved-but-dead address must
                // fail loudly instead of faking "playing".
                observeItemStatus(item, run: run)
                let deferred = attachSound(to: item, track: track, duration: trustedDuration, url: stream.url, run: run)
                player.replaceCurrentItem(with: item)
                currentTime = 0
                duration = trustedDuration ?? 0
                if !deferred { player.play() }
                armStartWatch(run: run)
                isPlaying = true
                resumeIfNeeded(for: track, at: resumePosition)
                updateNowPlaying()
                fetchArtwork(for: track)
                log("Playing own track \(track.videoId) via \(stream.upstream ?? "own library")")
                return
            }
            switch track.effectiveSource {
            case .youtube, .spotify:
                let videoId = try await youTubeVideoID(for: track)
                // (1.0.58) Stopped or superseded while resolving:
                // drop the result — never start playback under a
                // stopped track (Yingxia `loadCurrent`,
                // `MusicPlaybackSession.swift:854`: `guard
                // self.generation == run else { return }`).
                guard playGeneration == run else { return }
                // A prepared resolution (1.0.104, G13) skips the
                // InnerTube call entirely: the next song was found
                // while this one ended, and the preparation still
                // holds (`usable(for:)`).
                let media: ResolvedMedia
                if let ready = prepared.flatMap({ $0.usable(for: track.videoId) ? $0 : nil }),
                   let readyMedia = ready.media {
                    media = readyMedia
                    dropPrepared()
                } else {
                    media = try await client.resolveMedia(videoId: videoId, preferHighQuality: preferHighQuality)
                    guard playGeneration == run else { return }
                }
                consecutiveFailures = 0
                resolvedMedia = media
                resolvedChannelLabel = nil
                currentDegraded = false
                trustedDuration = media.trueDurationSeconds ?? track.durationSeconds
                let item = AVPlayerItem(url: media.audio.url)
                // (1.0.86) Watch this item's status and arm the
                // start watchdog (see observeItemStatus /
                // armStartWatch): a resolved-but-dead address must
                // fail loudly instead of faking "playing".
                observeItemStatus(item, run: run)
                let deferred = attachSound(to: item, track: track, duration: trustedDuration, url: media.audio.url, run: run)
                player.replaceCurrentItem(with: item)
                currentTime = 0
                duration = trustedDuration ?? 0
                if !deferred { player.play() }
                armStartWatch(run: run)
                isPlaying = true
                resumeIfNeeded(for: track, at: resumePosition)
                updateNowPlaying()
                fetchArtwork(for: track)
                log("Playing \(track.videoId) -> \(videoId) (\(media.audio.label), resolved at play time)")
            case .qq, .netease, .kuwo, .migu, .ext:
                let resolved: ResolvedSource
                if let ready = prepared.flatMap({ $0.usable(for: track.videoId) ? $0 : nil }),
                   let readySource = ready.source {
                    resolved = readySource
                    dropPrepared()
                    resolvedChannelLabel = resolved.stream.upstream
                } else {
                    resolved = try await resolveSourced(track)
                    // (1.0.58) Same guard as the YouTube branch above:
                    // stopped or superseded while resolving.
                    guard playGeneration == run else { return }
                }
                let stream = resolved.stream
                consecutiveFailures = 0
                resolvedMedia = nil
                // The probe is the stream's true length (Yingxia
                // `MusicPlaybackSession.start`, `:892`: `duration
                // = probe.duration ?? track.duration`); the catalog
                // duration is the fallback when the probe could not
                // say (HLS). The probe is also what a later
                // per-song quality switch resumes against.
                currentProbe = resolved.probe
                currentResolvedStream = stream
                currentResolved = resolved
                currentDegraded = resolved.degraded
                trustedDuration = resolved.probe?.duration ?? track.durationSeconds
                // Channel streams may need request headers (Migu's
                // referer, Nianxin's user agent): AVURLAsset carries
                // them, a bare AVPlayerItem(url:) cannot.
                let asset: AVURLAsset
                if !stream.headers.isEmpty {
                    asset = AVURLAsset(url: stream.url, options: ["AVURLAssetHTTPHeaderFieldsKey": stream.headers])
                } else {
                    asset = AVURLAsset(url: stream.url)
                }
                let item = AVPlayerItem(asset: asset)
                // (1.0.86) Watch this item's status and arm the
                // start watchdog (see observeItemStatus /
                // armStartWatch): a resolved-but-dead address must
                // fail loudly instead of faking "playing".
                observeItemStatus(item, run: run)
                let deferred = attachSound(to: item, track: track, duration: trustedDuration, url: stream.url, run: run)
                player.replaceCurrentItem(with: item)
                currentTime = 0
                duration = trustedDuration ?? 0
                if !deferred { player.play() }
                armStartWatch(run: run)
                isPlaying = true
                resumeIfNeeded(for: track, at: resumePosition)
                updateNowPlaying()
                fetchArtwork(for: track)
                log("Playing \(track.videoId) via \(stream.upstream ?? "unknown") (resolved at play time)")
            }
        } catch let error as PlaylistError {
            // (1.0.58) A stopped or superseded load must not count
            // this failure, give up, or advance to the next track
            // (Yingxia `loadCurrent`, `MusicPlaybackSession.swift:859`:
            // the catch path guards the generation too). The
            // counting/advance itself lives in `notePlayFailure`
            // (1.0.85), shared with `handleItemFailed`.
            guard playGeneration == run else { return }
            errorKey = error.localizationKey
            log("Play failed: \(error)")
            await notePlayFailure(run: run)
        } catch let error as SourceError {
            guard playGeneration == run else { return }
            log("Play failed: \(error)")
            // The channels only ran out of requests: wait for the
            // budget to free up and ask again, instead of skipping
            // the song (Yingxia `MusicQueue.budgetWait`,
            // `MusicQueue.swift:104-111`, #1309). At most
            // `budgetRetries` waits per song, and never past 90 s.
            // During the wait Yingxia shows only the busy notice
            // (`MusicPlaybackSession.songFailed`, :1352-1362), not
            // the error: every channel was already tried inside
            // the selection, so an error line claiming the next
            // channel is being tried would be false for the whole
            // wait (Jack, 2026-12-11). The notice stays up for
            // the wait instead of flashing for three seconds.
            if case .rateLimited(let until) = error,
               let wait = SourceResolver.budgetWait(after: until, retries: budgetRetriesUsed) {
                errorKey = nil
                notice = String(format: String(localized: "play.budgetWait"), Int(wait.rounded(.up)))
                try? await Task.sleep(for: .seconds(wait))
                guard playGeneration == run, !Task.isCancelled else { return }
                notice = nil
                await playCurrent(resumePosition: resumePosition, budgetRetriesUsed: budgetRetriesUsed + 1)
                return
            }
            errorKey = error.localizationKey
            // No channels at all, and nothing was even asked: there
            // is nothing to advance to — stop at once (Yingxia
            // `MusicQueue.skipsAfterFailure`). The Channels sheet's
            // rows were refreshed by `resolveSourced` before the
            // throw, so an outcome other than `.notTried` means a
            // channel was asked.
            let stopAtOnce = error == .noChannels && !channelAttempts.contains { $0.outcome != .notTried }
            await notePlayFailure(run: run, stopAtOnce: stopAtOnce)
        } catch {
            guard playGeneration == run else { return }
            errorKey = "play.error"
            log("Play failed: \(error)")
            await notePlayFailure(run: run)
        }
    }

    /// Resolve a sourced track through the channel chain, in
    /// subscription order, skipping channels the user disabled.
    /// Returns the whole selection (stream + probe + candidate):
    /// the player mounts the stream and keeps the probe for a
    /// later per-song quality switch. Throws the last channel's
    /// `SourceError` (or `.noChannels` when nothing could even
    /// be attempted). Either way the Channels sheet's rows are
    /// refreshed from the resolver.
    private func resolveSourced(_ track: PlaylistTrack) async throws -> ResolvedSource {
        do {
            let resolved = try await resolveSourcedTrack(track)
            resolvedChannelLabel = resolved.stream.upstream
            await refreshChannelAttempts()
            return resolved
        } catch {
            await refreshChannelAttempts()
            throw error
        }
    }

    /// Read the resolver's last per-channel outcomes into the
    /// Channels sheet's rows.
    private func refreshChannelAttempts() async {
        let settings = settingsStore?.settings ?? PluginSettings()
        guard let resolver = resolver(for: settings) else { return }
        channelAttempts = await resolver.lastResolveAttempts()
    }

    /// Play a channel the viewer picked, at the same second when
    /// it is the same recording (1.0.104, G12): Yingxia
    /// `MusicPlaybackSession.choose`
    /// (`MusicPlaybackSession.swift:654-668`): the picked
    /// candidate is re-resolved, then started at the current
    /// second when the probe says it is the same recording.
    /// The prepared next song (if any) is dropped so the new
    /// choice is actually used. A track with no channel stream
    /// (YouTube / own / local, or a resolver built without a
    /// prober) keeps the old behaviour: the next resolution asks
    /// that provider first and the track restarts.
    public func chooseChannel(provider: String) {
        guard let track = queue?.currentTrack else { return }
        dropPrepared()
        dropIncoming()
        guard let resolved = currentResolved, let previous = currentProbe,
              let platform = resolved.candidate.platform else {
            preferredProviderForNextResolve = provider
            launchLoad()
            return
        }
        let settings = settingsStore?.settings ?? PluginSettings()
        guard let resolver = resolver(for: settings) else { return }
        let preference = MusicQualityPreference.from(settings.audioQuality)
        let candidate = MusicCandidate(
            route: MusicRoutes.Route(platform, provider), songID: resolved.candidate.songID)
        let at = currentTime
        let run = playGeneration
        Task {
            do {
                var chosen = try await resolver.refresh(
                    candidate: candidate, track: track, preference: preference,
                    key: settings.key(for: "hyw"))
                guard self.playGeneration == run else { return }
                chosen = ResolvedSource(
                    stream: chosen.stream, candidate: chosen.candidate, probe: chosen.probe,
                    untried: resolved.untried.filter { $0 != candidate }, degraded: chosen.degraded)
                let resumeAt: Double?
                if let nextProbe = chosen.probe, MusicRecovery.canResume(from: previous, to: nextProbe) {
                    resumeAt = at
                } else {
                    resumeAt = nil
                }
                self.switchStream(to: chosen, at: resumeAt, run: run)
                await self.refreshChannelAttempts()
            } catch {
                // The pick did not resolve: fall back to a full
                // load asking that provider first, so the failure
                // surfaces through the normal path instead of
                // leaving the old channel playing with no answer.
                self.log("Choose channel failed: \(error)")
                self.preferredProviderForNextResolve = provider
                self.launchLoad()
            }
        }
    }

    /// Whether this song can be played at another quality: a
    /// channel's stream, not a file or a source's (Yingxia
    /// `MusicPlaybackSession.offersQuality`,
    /// `MusicPlaybackSession.swift:1790-1796`).
    var offersQuality: Bool {
        guard let track = currentTrack,
              let stream = currentResolvedStream, !stream.url.isFileURL else { return false }
        switch track.effectiveSource {
        case .qq, .netease, .kuwo, .migu, .ext: return true
        default: return false
        }
    }

    /// The current channel stream's format, read from the audio
    /// itself (nil when unverified or not a channel stream): the
    /// More menu's Quality row shows its label, or "Quality to
    /// be confirmed".
    var currentQualityFormat: MusicAudioFormat? { currentProbe?.format }

    /// The default audio quality (Settings › Audio Quality), for
    /// the More menu's Default Quality picker.
    var defaultAudioQuality: AudioQualityPreference {
        get { settingsStore?.settings.audioQuality ?? .losslessFirst }
        set { settingsStore?.settings.audioQuality = newValue }
    }

    /// Play the current song at another quality, from the same
    /// second when it is the same recording (Yingxia
    /// `MusicPlaybackSession.playQuality`,
    /// `MusicPlaybackSession.swift:1766-1788`, #4882): the song
    /// plays on while the channels are asked again, and stays as
    /// it is when none has it at that quality. Not for a
    /// downloaded song, which is its file.
    func playQuality(_ preference: MusicQualityPreference) {
        guard let track = currentTrack, offersQuality,
              let playing = currentProbe, let playingStream = currentResolvedStream else { return }
        qualityTask?.cancel()
        changingQuality = true
        let trackID = track.videoId
        let run = playGeneration
        qualityTask = Task { [weak self] in
            guard let self else { return }
            let settings = self.settingsStore?.settings ?? PluginSettings()
            guard let resolver = self.resolver(for: settings) else {
                self.changingQuality = false
                return
            }
            let found = try? await resolver.select(
                trackIDs: track.allSongIDs,
                track: track,
                preference: preference,
                key: settings.key(for: "hyw"),
                disabledProviders: settings.disabledChannels,
                hedgeSlowLX: preference == .losslessOnly)
            // A cancelled switch never touches the flag: the newer
            // switch owns it now (Yingxia's guard order).
            guard !Task.isCancelled, self.currentTrack?.videoId == trackID, self.playGeneration == run else { return }
            self.changingQuality = false
            guard let found, found.stream.url != playingStream.url,
                  !(preference.wantsLossless && !(found.probe?.format.isLossless ?? false)) else {
                self.flash(found == nil || preference.wantsLossless
                    ? String(localized: "play.quality.unavailable")
                    : String(localized: "play.quality.same"))
                return
            }
            let at = self.currentTime
            let resumeAt = (found.probe.map { MusicRecovery.canResume(from: playing, to: $0) } ?? false) && at > 1 ? at : nil
            self.switchStream(to: found, at: resumeAt, run: run)
            await self.refreshChannelAttempts()
        }
    }

    /// Mount a new stream for the SAME song (the per-song quality
    /// switch): the song plays on from `seconds` when the new
    /// stream can resume there, else from the start. Unlike
    /// `playCurrent`, nothing about the track resets — the lyrics,
    /// the liked flag and the failure count all belong to the
    /// song, not the stream. The seek is unconditional: this is
    /// the switch's own resume, not the resume setting
    /// (`resumeIfNeeded` honours the setting and must not gate
    /// it). Yingxia `MusicPlaybackSession.start(selection, at:)`
    /// (`MusicPlaybackSession.swift:892`).
    private func switchStream(to resolved: ResolvedSource, at seconds: Double?, run: Int) {
        guard playGeneration == run, let track = currentTrack else { return }
        let stream = resolved.stream
        let asset: AVURLAsset
        if !stream.headers.isEmpty {
            asset = AVURLAsset(url: stream.url, options: ["AVURLAssetHTTPHeaderFieldsKey": stream.headers])
        } else {
            asset = AVURLAsset(url: stream.url)
        }
        let item = AVPlayerItem(asset: asset)
        observeItemStatus(item, run: run)
        let deferred = attachSound(to: item, track: track,
                                   duration: resolved.probe?.duration ?? track.durationSeconds,
                                   url: stream.url, run: run)
        player.replaceCurrentItem(with: item)
        trustedDuration = resolved.probe?.duration ?? track.durationSeconds
        currentProbe = resolved.probe
        currentResolvedStream = stream
        currentResolved = resolved
        currentDegraded = resolved.degraded
        resolvedChannelLabel = stream.upstream
        currentTime = seconds ?? 0
        duration = trustedDuration ?? 0
        if !deferred { player.play() }
        armStartWatch(run: run)
        isPlaying = true
        if let seconds {
            player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
        }
        updateNowPlaying()
    }

    /// Resolve a sourced track without touching player state -
    /// prepare-next (1.0.104, G13) uses this so the next track's
    /// channel label is not shown before the track actually plays.
    private func resolveSourcedTrack(_ track: PlaylistTrack) async throws -> ResolvedSource {
        let settings = settingsStore?.settings ?? PluginSettings()
        guard let resolver = resolver(for: settings) else { throw SourceError.noChannels }
        let preferred = preferredProviderForNextResolve
        preferredProviderForNextResolve = nil
        let disabled = settings.disabledChannels
        return try await resolver.select(
            trackIDs: track.allSongIDs,
            track: track,
            preference: MusicQualityPreference.from(settings.audioQuality),
            key: settings.key(for: "hyw"),
            disabledProviders: disabled,
            preferredProvider: preferred
        )
    }

    /// The channel-chain resolver for the current listing +
    /// settings, cached so the per-channel request budgets survive
    /// across tracks. Rebuilt when the channel list, the LX source
    /// list, or the relevant settings change.
    private func resolver(for settings: PluginSettings) -> SourceResolver? {
        guard let subscription else { return nil }
        let lx = lxSources?.providersAndRoutes() ?? ([], [])
        let ext = extSources?.providersAndRoutes() ?? ([], [])
        let fingerprint = [
            subscription.listing.channels.map(\.id).joined(separator: ","),
            lx.0.map(\.id).joined(separator: ","),
            lx.1.map { "\($0.platform.rawValue):\($0.provider)" }.joined(separator: ","),
            ext.0.map(\.id).joined(separator: ","),
            ext.1.map { "\($0.platform.rawValue):\($0.provider)" }.joined(separator: ","),
            settings.disabledChannels.sorted().joined(separator: ","),
            settings.hywKey.isEmpty ? "" : "key",
            settings.audioQuality.rawValue
        ].joined(separator: "|")
        if cachedResolver == nil || cachedResolverFingerprint != fingerprint {
            cachedResolver = subscription.makeResolver(
                settings: settings, extraProviders: lx.0 + ext.0, extraOrder: lx.1 + ext.1,
                catalogs: [QQMusicCatalog(), NeteaseMusicCatalog(), KuwoMusicCatalog(), MiguMusicCatalog()],
                health: healthStore)
            cachedResolverFingerprint = fingerprint
        }
        return cachedResolver
    }

    /// Whether the resolver has any provider to ask at all —
    /// Yingxia `MusicResolver.hasChannels`
    /// (`Sources/TVCore/MusicResolution.swift:298`): any channel
    /// (a listed one, an LX Music source or a music extension).
    /// The same inputs `resolver(for:)` feeds `makeResolver`,
    /// so this answers for the resolver that just failed. Used
    /// by the download resolve (1.0.100): `noChannels` with
    /// providers means the LX sources were asked and had nothing
    /// (`NoSourceCouldPlay`), without them it means there is
    /// nothing to ask at all.
    private var resolverHasProviders: Bool {
        guard let subscription else { return false }
        if !subscription.listing.channels.isEmpty { return true }
        if let lx = lxSources, !lx.providersAndRoutes().0.isEmpty { return true }
        if let ext = extSources, !ext.providersAndRoutes().0.isEmpty { return true }
        return false
    }

    /// Whether the HLS rendition picker prefers the high (LC-AAC)
    /// rendition — from settings (`auto` / `high` = yes).
    private var preferHighQuality: Bool {
        settingsStore?.preferHighQuality ?? true
    }

    /// The Now Playing style from settings (standard blurred-cover
    /// / glass heavier Liquid Glass). Defaults to standard.
    public var playerStyle: PlayerStyle {
        settingsStore?.settings.playerStyle ?? .standard
    }

    /// The glass tint from settings, for an appearance (1.0.102,
    /// Yingxia `LiquidGlass`: the skins read `scheme == .dark ?
    /// darkTint : lightTint`, `App/MusicPlayerSkins.swift:509`):
    /// the glass skin tints its panel with it. Default 1.0 (the
    /// material as designed).
    public func glassTint(for scheme: ColorScheme) -> Double {
        settingsStore?.settings.glassTint(dark: scheme == .dark) ?? 1.0
    }

    /// Open the full-screen Now Playing view. All four styles
    /// are free (1.0.10: no Pro trial, no counting, no refusal).
    public func openNowPlaying() {
        presentedStyle = settingsStore?.settings.playerStyle ?? .standard
        nowPlayingPresented = true
    }

    /// Switch the Now Playing style: from the settings Picker,
    /// the home toolbar palette menu, or the track "more" menu.
    /// Applies at once while Now Playing is open; otherwise the
    /// choice waits for the next open.
    public func setPlayerStyle(_ style: PlayerStyle) {
        settingsStore?.settings.playerStyle = style
        presentedStyle = style
    }

    /// Whether the lyrics toggle shows in Now Playing (Phase 4).
    public var lyricsEnabled: Bool {
        settingsStore?.settings.lyricsEnabled ?? true
    }

    /// Whether the "Play Video" action applies to the current
    /// track: only YouTube / Spotify tracks have an HLS master to
    /// play. Sourced tracks are audio-only.
    public var showsVideoAction: Bool {
        guard let track = currentTrack else { return false }
        return track.effectiveSource == .youtube || track.effectiveSource == .spotify
    }

    /// Whether the "Play MV" action applies to the current track:
    /// sourced tracks are audio-only, so their video is the
    /// artist's music video found on YouTube ("<title> <artist>
    /// MV", first result, HLS master). YouTube / Spotify tracks
    /// already have their own video.
    public var showsMVAction: Bool {
        guard let track = currentTrack else { return false }
        switch track.effectiveSource {
        case .qq, .netease, .kuwo, .migu, .ext: return true
        case .youtube, .spotify: return false
        }
    }

    // MARK: - Prepared next, history, resume (Phase 4)


    // MARK: - Sound and crossfade (1.0.106)
    //
    // Yingxia `MusicPlaybackSession` sound wiring
    // (`App/MusicPlaybackSession.swift`, HEAD 1e1ac37): `setItem`
    // puts the tap on before the song plays (`:951-980`),
    // `crossfadeIfDue` / `makeIncoming` / `takeIncoming` /
    // `retirePlayer` / `endTail` run the fade (`:1625-1760`), and
    // the handoff class sits at `:1870-1891`. Aloha's mounts are
    // per-tail (the 1.0.88 shared-mount lesson, pinned in
    // check-project.py), so each tail calls `attachSound` beside
    // its own `observeItemStatus` instead of one shared mount.

    /// Put Sound on a song about to play (Yingxia `setItem`'s
    /// tap half, `MusicPlaybackSession.swift:951-980`): the
    /// outgoing item's tap finishes first (its measure is kept
    /// when nearly all of it was heard), the controller learns
    /// the song even while Sound is off (so turning it on
    /// mid-song reaches it), and when a tap is needed the song
    /// is played once the tap is on — what installing waits for,
    /// the asset's tracks, is what playing waits for anyway.
    /// Returns true when the play is deferred to that install;
    /// the caller then skips its own `player.play()`. With Sound
    /// off there is no tap and nothing is deferred: the song
    /// plays untouched, exactly as before this version.
    private func attachSound(to item: AVPlayerItem, track: PlaylistTrack, duration: Double?, url: URL, run: Int) -> Bool {
        if let old = player.currentItem, old !== item {
            sound.finish(old)
        }
        guard let tap = sound.playing(item, track: track, duration: duration, url: url) else { return false }
        Task { [weak self] in
            guard let self else { return }
            await self.sound.install(tap, on: item, url: url)
            guard self.playGeneration == run, self.player.currentItem === item, self.isPlaying else { return }
            self.player.play()
        }
        return true
    }

    /// Whether the next song should fade in over this one, and
    /// starting it (Yingxia `crossfadeIfDue`,
    /// `MusicPlaybackSession.swift:1625-1655`): only with
    /// crossfade on, playing, not Repeat One, not when the Sleep
    /// Timer stops at this song's end, not between tracks of an
    /// album played in order, and only into a song ready by
    /// then — one that isn't starts when this one ends, as
    /// without crossfade. Aloha has no `phase` / `seekingTo` /
    /// cued state to guard on; `isPlaying`, the player's own
    /// status and the video flag guard instead (stated gap).
    private func crossfadeIfDue() {
        let settings = sound.settings
        guard settings.crossfade, isPlaying, !isResolving, !videoPresented,
              player.timeControlStatus == .playing, !sleepEndsWithItem,
              detachedTrack == nil,
              let track = currentTrack, let queue,
              let item = player.currentItem, let tap = sound.tap(for: item), tap.prepared
        else { return }
        var copy = queue
        guard let next = copy.next() else { return }
        let duration = trustedDuration ?? self.duration
        guard duration > 0,
              MusicCrossfade.applies(current: track, next: next, queue: queue,
                                     shuffled: queue.isShuffling,
                                     repeatOne: queue.repeatMode == .one,
                                     duration: duration, seconds: settings.crossfadeSeconds)
        else { return }
        let seconds = settings.crossfadeSeconds
        // Made once an early start could come: silence counts
        // from `quietWindow` before the planned fade.
        let makeFrom = duration - seconds - MusicCrossfade.quietWindow - MusicCrossfade.preroll
        if currentTime < makeFrom - 10 { dropIncoming(); return }
        if incoming?.trackID != next.videoId, currentTime >= makeFrom {
            makeIncoming(next, seconds: seconds)
        }
        // The time the tap has processed to runs ahead of what
        // is heard: the fade starts there, never on sound
        // already gone out at full level.
        let now = tap.processor.processedTime ?? currentTime
        guard let incoming, incoming.trackID == next.videoId, incoming.ready,
              incoming.item.status == .readyToPlay,
              let start = MusicCrossfade.start(duration: duration, seconds: seconds,
                                                quietSince: tap.processor.quietSince, now: now)
        else { return }
        let length = min(seconds, max(0.5, duration - start))
        tap.processor.fadeOut(from: start, over: length)
        incoming.fading = length
        incoming.outgoing = tap
        log("Crossfade at \(start)s of \(duration)s over \(length)s")
        // Advance: the queue moves to the incoming song and
        // `playCurrent` takes it over (the pending flag keeps
        // staging from dropping it).
        var advanced = queue
        guard advanced.next()?.videoId == next.videoId else {
            dropIncoming()
            return
        }
        self.queue = advanced
        crossfadeHandoffPending = true
        launchLoad()
    }

    /// The next song on its own player, paused, its tap fading
    /// it in from its first sound (Yingxia `makeIncoming`,
    /// `MusicPlaybackSession.swift:1657-1688`). Needs its
    /// channel found (`prepared`), its own address, or its file
    /// downloaded; otherwise tried again on the next tick. The
    /// payload carries what `playCurrent`'s branch for the song
    /// would have set, so taking it over sets the same state.
    private func makeIncoming(_ next: PlaylistTrack, seconds: Double) {
        dropIncoming()
        let payload: MusicCrossfadeHandoff.Payload
        let item: AVPlayerItem
        let url: URL
        let duration: Double?
        if let selection = localSelection(for: next) {
            payload = .local(selection)
            item = AVPlayerItem(url: selection.url)
            url = selection.url
            duration = selection.probe.duration ?? next.durationSeconds
        } else if preparedFor == next.videoId, let stream = preparedOwnStream {
            payload = .own(stream)
            item = AVPlayerItem(asset: AVURLAsset(url: stream.url))
            url = stream.url
            duration = next.durationSeconds
        } else if let ready = prepared.flatMap({ $0.usable(for: next.videoId) ? $0 : nil }),
                  let source = ready.source {
            payload = .source(source)
            let asset = source.stream.headers.isEmpty
                ? AVURLAsset(url: source.stream.url)
                : AVURLAsset(url: source.stream.url,
                             options: ["AVURLAssetHTTPHeaderFieldsKey": source.stream.headers])
            item = AVPlayerItem(asset: asset)
            url = source.stream.url
            duration = source.probe?.duration ?? next.durationSeconds
        } else if let ready = prepared.flatMap({ $0.usable(for: next.videoId) ? $0 : nil }),
                  let media = ready.media {
            payload = .media(media)
            item = AVPlayerItem(url: media.audio.url)
            url = media.audio.url
            duration = media.trueDurationSeconds ?? next.durationSeconds
        } else { return }
        guard let tap = sound.makeTap(for: item, track: next, duration: duration) else { return }
        tap.processor.fadeIn(over: seconds)
        let player = AVPlayer()
        player.allowsExternalPlayback = false
        let handoff = MusicCrossfadeHandoff(trackID: next.videoId, payload: payload,
                                            player: player, item: item, tap: tap, url: url)
        incoming = handoff
        // Set on its player it loads and buffers while paused;
        // the tap goes on before it plays.
        player.replaceCurrentItem(with: item)
        handoff.task = Task { [weak self, weak handoff] in
            guard let self, let handoff else { return }
            // A stream the tap can't reach (HLS) can't fade in:
            // it waits for this song's end instead.
            let tapped = await self.sound.install(tap, on: handoff.item, url: url)
            guard !Task.isCancelled else { return }
            handoff.ready = tapped
            self.log("Crossfade: next song \(tapped ? "ready" : "not tappable")")
        }
    }

    private func dropIncoming() {
        guard let handoff = incoming else { return }
        incoming = nil
        handoff.task?.cancel()
        handoff.player.pause()
        handoff.player.replaceCurrentItem(with: nil)
        sound.finish(handoff.item)
    }

    /// The crossfade's song, when it is the one to play now,
    /// from its start, and ready; dropped otherwise (Yingxia
    /// `takeIncoming`, `MusicPlaybackSession.swift:1695-1703`).
    private func takeIncoming(for trackID: String, at resumeAt: Double?) -> MusicCrossfadeHandoff? {
        guard let handoff = incoming else { return nil }
        guard handoff.trackID == trackID, resumeAt == nil, handoff.ready,
              handoff.item.status == .readyToPlay else {
            dropIncoming()
            return nil
        }
        incoming = nil
        return handoff
    }

    /// The crossfade's song becomes the player's song (Yingxia
    /// `retirePlayer` + `loadCurrent`'s handoff start,
    /// `MusicPlaybackSession.swift:1705-1743`): the old player
    /// plays its fade out and is let go, or, when the song ended
    /// before a fade, stops now and the new one starts without
    /// fading in. The state set is the branch's own, from the
    /// payload `makeIncoming` carried.
    private func startHandoff(_ handoff: MusicCrossfadeHandoff, track: PlaylistTrack, run: Int) {
        endTail(quick: true)
        if let timeObserver = observationTokens.timeObserver, let oldPlayer = observationTokens.player {
            oldPlayer.removeTimeObserver(timeObserver)
        }
        observationTokens.timeObserver = nil
        itemStatusObservation = nil
        let old = player
        sound.finish(old.currentItem)
        if handoff.fading > 0, let outgoing = handoff.outgoing {
            tail = old
            tailTap = outgoing
            let wait = handoff.fading + 1
            tailEnd = Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                self?.endTail(quick: false)
            }
        } else {
            old.pause()
            old.replaceCurrentItem(with: nil)
            handoff.tap.processor.fadeIn(over: 0)
        }
        player = handoff.player
        configurePlayer()
        dropPrepared()
        consecutiveFailures = 0
        switch handoff.payload {
        case .local(let selection):
            resolvedMedia = nil
            resolvedChannelLabel = nil
            currentResolved = nil
            currentResolvedStream = nil
            currentProbe = selection.probe.probeResult()
            let settings = settingsStore?.settings ?? PluginSettings()
            currentDegraded = MusicQualityPreference.from(settings.audioQuality).wantsLossless
                && !selection.probe.isLossless
            trustedDuration = selection.probe.duration ?? track.durationSeconds
        case .own(let stream):
            resolvedMedia = nil
            resolvedChannelLabel = stream.upstream
            currentResolved = nil
            currentResolvedStream = nil
            currentDegraded = false
            trustedDuration = track.durationSeconds
        case .media(let media):
            resolvedMedia = media
            resolvedChannelLabel = nil
            currentResolved = nil
            currentResolvedStream = nil
            currentDegraded = false
            trustedDuration = media.trueDurationSeconds ?? track.durationSeconds
        case .source(let resolved):
            resolvedMedia = nil
            resolvedChannelLabel = resolved.stream.upstream
            currentProbe = resolved.probe
            currentResolvedStream = resolved.stream
            currentResolved = resolved
            currentDegraded = resolved.degraded
            trustedDuration = resolved.probe?.duration ?? track.durationSeconds
        }
        // The tap is already on; this only tells the controller
        // the song is the current one now.
        _ = sound.playing(handoff.item, track: track, duration: trustedDuration, url: handoff.url)
        observeItemStatus(handoff.item, run: run)
        currentTime = 0
        duration = trustedDuration ?? 0
        player.play()
        armStartWatch(run: run)
        isPlaying = true
        updateNowPlaying()
        fetchArtwork(for: track)
        log("Playing \(track.videoId) (crossfade handoff over \(handoff.fading)s)")
    }

    /// Lets the fading song go (Yingxia `endTail`,
    /// `MusicPlaybackSession.swift:1745-1760`): once its fade is
    /// over, or, `quick`, now (a skip, pause or seek), faded
    /// away within 80 ms from wherever its fade is rather than
    /// cut, which would click.
    private func endTail(quick: Bool) {
        tailEnd?.cancel()
        tailEnd = nil
        guard let tail else { return }
        self.tail = nil
        let tap = tailTap
        tailTap = nil
        if quick, tail.rate > 0, let tap, let at = tap.processor.processedTime {
            tap.processor.fadeAway(at: at, within: 0.08)
            Task {
                try? await Task.sleep(for: .milliseconds(500))
                tail.pause()
                tail.replaceCurrentItem(with: nil)
            }
        } else {
            tail.pause()
            tail.replaceCurrentItem(with: nil)
        }
    }

    /// Drop the prepared next song (1.0.104, G13): Yingxia
    /// `MusicPlaybackSession.dropPrepared` — the preparation is
    /// consumed once by `playCurrent`, and dropped whenever the
    /// queue changes, playback stops, or a new choice is made.
    private func dropPrepared() {
        prepareTask?.cancel()
        prepareTask = nil
        prepared = nil
        preparedFor = nil
        preparedOwnStream = nil
    }

    /// Find the next song's channel during the last seconds of
    /// this one, so it plays as soon as this one ends (1.0.104,
    /// G13): the search of the channels took seconds of silence
    /// between songs. Yingxia
    /// `MusicPlaybackSession.prepareNextIfDue`
    /// (`MusicPlaybackSession.swift:741-770`): once for each next
    /// song; not when this song repeats, and not for a downloaded
    /// song (its file), an own song (its source) or when the Sleep
    /// Timer stops at this song's end. The tick calls this on
    /// every `.playing` tick; the guards make it run once per
    /// next song. (Yingxia also skips a TVBox episode source,
    /// `next.source == nil` — Aloha has no episode tracks, so
    /// that guard has no counterpart here.)
    private func prepareNextIfDue() {
        // (1.0.106) Earlier with crossfade on, whose fade may
        // start once the song has gone quiet, up to `quietWindow`
        // before the planned fade, with the next song's player
        // made `preroll` before (Yingxia `prepareLead`,
        // `MusicPlaybackSession.swift:773-778`).
        let soundSettings = sound.settings
        let lead = soundSettings.crossfade
            ? max(MusicPreparedSelection.lead,
                  soundSettings.crossfadeSeconds + MusicCrossfade.quietWindow + MusicCrossfade.preroll + 12)
            : MusicPreparedSelection.lead
        guard isPlaying, let queue, queue.repeatMode != .one,
              MusicPreparedSelection.isDue(position: currentTime, duration: duration, lead: lead) else { return }
        var copy = queue
        guard let next = copy.next(), preparedFor != next.videoId else { return }
        guard !sleepEndsWithItem, localFileURL(for: next) == nil else { return }
        prepareTask?.cancel()
        prepareTask = nil
        prepared = nil
        preparedOwnStream = nil
        preparedFor = next.videoId
        prepareTask = Task {
            // (1.0.106) A song of the listener's own server or
            // folder: its address there, so a crossfade can reach
            // it too (Yingxia `prepareNextIfDue`, `:759-763`).
            if next.isOwn {
                guard let stream = try? await MusicOwnPlayback.selection(for: next),
                      !Task.isCancelled else { return }
                self.preparedOwnStream = stream
                return
            }
            switch next.effectiveSource {
            case .youtube, .spotify:
                guard let videoId = try? await youTubeVideoID(for: next),
                      let media = try? await client.resolveMedia(videoId: videoId, preferHighQuality: preferHighQuality),
                      !Task.isCancelled else { return }
                self.prepared = MusicPreparedSelection(trackID: next.videoId, source: nil, media: media, cache: nil)
            case .qq, .netease, .kuwo, .migu, .ext:
                guard let resolved = try? await resolveSourcedTrack(next),
                      !Task.isCancelled else { return }
                self.prepared = MusicPreparedSelection(trackID: next.videoId, source: resolved, media: nil, cache: nil)
            }
        }
    }

    /// Record what started playing in Recently Played (Yingxia
    /// `MusicPlaybackSession.statusChanged`,
    /// `App/MusicPlaybackSession.swift:1536-1539`: on `.playing`,
    /// once per track — `if let collection = queue?.collection {
    /// library.recordPlay(collection) } else if track.source == nil
    /// { library.recordPlay(track) }`). A song of an album or
    /// playlist records the album or playlist instead of the song
    /// (`MusicQueue.collection`, `MusicQueue.swift:11`). Only on
    /// success: a track that failed to resolve records nothing.
    /// (1.0.104, G14) Called only from the tick's first
    /// `.playing` for the track (`recordedPlay` guards it);
    /// the mount-time calls are gone, so a song that never
    /// sounded counts as nothing.
    /// (1.0.54, Task G) Yingxia's `track.source` there is
    /// `MusicSourceEpisode?` (`MusicModels.swift:64`) — set only
    /// for an episode of a TVBox source, so nil for every ordinary
    /// song. Our `PlaylistTrack.source` is `PlaylistSource?`, the
    /// catalog platform, non-nil for every track — the copied
    /// condition was false for every ordinary song, so standalone
    /// songs were never recorded at play start (1.0.53) and
    /// Recently Played filled with collection rows. This plugin
    /// has no episode tracks, so no-collection -> record the
    /// track is the faithful port of Yingxia's condition.
    private func recordStartedPlaying() {
        guard let track = currentTrack else { return }
        // (1.0.93) A server play is told to the server at once
        // (`submission: false` = now playing, not the counted
        // play — Yingxia `MusicPlaybackSession.swift:1538`).
        // Failures are silent (`MusicServerLibrary.scrobble`);
        // a non-server track no-ops there.
        MusicServerLibrary.shared.scrobble(track, submission: false)
        Task {
            if let collection = queue?.collection {
                try? await historyStore?.record(collection: collection)
            } else if let savedPlaylist = queue?.savedPlaylist {
                try? await historyStore?.record(savedPlaylistID: savedPlaylist.playlistId)
            } else {
                try? await historyStore?.recordPlay(track: track)
            }
            onHistoryChanged?()
        }
    }

    /// Record the current track's position in the history store
    /// (its resume point). Called on pause, stop, and track
    /// change. A finished track (last 10 s) has no resume point -
    /// see PlaybackHistoryStore. (1.0.53) A track of an album or
    /// playlist is NOT recorded on its own — Yingxia records the
    /// collection instead of each song (`MusicQueue.collection`,
    /// `MusicQueue.swift:11`); the position lives in the resume
    /// point (`PlaybackResumePoint`), not in a per-track entry.
    /// (1.0.54, Task H) The same holds for a track of a saved
    /// list — the list is recorded instead, the position lives in
    /// the resume point.
    private func recordHistoryPosition() {
        guard currentCollection == nil, currentSavedPlaylist == nil else { return }
        guard let track = currentTrack, currentTime > 0 else { return }
        let position = currentTime
        Task {
            try? await historyStore?.record(track: track, position: position)
            onHistoryChanged?()
        }
    }

    /// Save where listening is: the WHOLE queue, the current
    /// index, the position, and the shuffle state (Yingxia
    /// `MusicPlaybackSession.saveResumePoint`, :1406-1412 —
    /// `library.saveResumePoint(MusicResumePoint(queue: queue,
    /// position: position, shuffled: shuffled, unshuffled:
    /// unshuffled))`). Called at once on pause and stop, and
    /// every few seconds of playback from the time observer
    /// (force: false). The per-track history entry keeps its own
    /// position separately (see `recordHistoryPosition`); the
    /// point is what the continue card restores. A finished
    /// track has no resume point — that rule lives at read time
    /// (`PlaybackResumePoint.isResumable`), as it does for
    /// `PlaybackHistoryStore.resumePosition`.
    private func saveResumePoint(force: Bool) {
        guard let queue, queue.currentTrack != nil else { return }
        let position = currentTime
        guard force || abs(position - lastSavedResumePosition) >= 5 else { return }
        lastSavedResumePosition = position
        let point = PlaybackResumePoint(
            tracks: queue.tracks,
            currentIndex: queue.currentIndex,
            position: position,
            isShuffling: queue.isShuffling,
            order: queue.order,
            source: playlist?.displayTitle,
            collection: queue.collection
        )
        Task {
            try? await historyStore?.saveResumePoint(point)
            onHistoryChanged?()
        }
    }

    /// Continue where listening stopped: restore the whole saved
    /// queue at its position (Yingxia
    /// `MusicPlaybackSession.resume`, :512-518 — `play(point.queue,
    /// at: point.position, keepingOrder: true)`, then shuffle
    /// state back). The queue is restored as it was — the same
    /// tracks, index, and play order — so the tracks after the
    /// resumed one play when it ends. The saved position reaches
    /// the track through `playCurrent(resumePosition:)` (the
    /// per-track history entry alone cannot be trusted: it is
    /// only written on pause/stop/track-change, so an app killed
    /// mid-track would resume the stopped track from its start).
    /// A no-op when the point is empty or resume is switched off
    /// (same `resumePlayback` gate as a fresh play).
    public func resumeFromPoint(_ point: PlaybackResumePoint) {
        guard settingsStore?.settings.resumePlayback ?? true else { return }
        guard !point.tracks.isEmpty, point.currentTrack != nil else { return }
        playlist = SavedPlaylist(
            playlistId: "resume",
            title: point.source ?? L.string("history.title"),
            sourceInput: "",
            isComplete: true,
            tracks: point.tracks,
            source: point.tracks.first?.source
        )
        detachedTrack = nil
        dropPrepared()
        lastSavedResumePosition = point.position
        queue = PlaybackQueue(
            tracks: point.tracks,
            startIndex: point.currentIndex,
            isShuffling: point.isShuffling,
            order: point.order,
            collection: point.collection
        )
        launchLoad(resumePosition: point.position)
    }

    /// Resume from the saved position, when the setting is on and
    /// a resume point exists for this track. The guard keeps a
    /// stale seek from landing on a track that has since changed.
    /// (1.0.104, G12) The position only applies when it is more
    /// than 5 s before the end — Yingxia `loadCurrent`
    /// (`MusicPlaybackSession.swift:846,857,871,883,903`):
    /// `resumeAt.flatMap { seconds < length - 5 ? seconds : nil }`.
    /// A point at the very end would resume into the end stall.
    private func resumeIfNeeded(for track: PlaylistTrack, at override: Double? = nil) {
        guard settingsStore?.settings.resumePlayback ?? true else { return }
        Task {
            let position: Double?
            if let override, override > 0 {
                position = override
            } else {
                position = await historyStore?.resumePosition(for: track)
            }
            let length = trustedDuration ?? track.durationSeconds
            guard let position, position > 0,
                  length.map({ position < $0 - 5 }) == true,
                  currentTrack?.videoId == track.videoId else { return }
            await player.seek(to: CMTime(seconds: position, preferredTimescale: 600))
            currentTime = position
            updateNowPlaying()
        }
    }

    /// The YouTube videoId to play for a track. YouTube tracks carry
    /// their own; Spotify tracks are matched by InnerTube search
    /// ("<title> <artist>", first video result), cached in memory
    /// for the session so a track is only searched once. A failed
    /// search or no match throws `.noAudioFormat`, so the caller
    /// skips the track under the existing skip rule.
    /// Whether the Spotify track now playing was matched to a
    /// YouTube video no candidate verified (1.0.42): the first
    /// result plays, but its title/artist/duration did not
    /// confirm it is the same recording. Reset on every new
    /// match; false for YouTube tracks (no matching involved).
    var spotifyMatchUnverified = false

    private func youTubeVideoID(for track: PlaylistTrack) async throws -> String {
        guard track.effectiveSource == .spotify else {
            spotifyMatchUnverified = false
            return track.videoId
        }
        if let cached = resolvedVideoIDs[track.videoId] { return cached }
        let query = [track.title, track.artist].compactMap { $0 }.joined(separator: " ")
        let candidates = try await client.searchVideoCandidates(query: query)
        guard let first = candidates.first else {
            throw PlaylistError.noAudioFormat
        }
        // Verify, don't trust the first result (1.0.42): a live
        // version, remix, cover, or wrong-artist video must not
        // play silently under the Spotify track's title.
        // YouTube titles are built as "Artist - Title
        // (Official Video)": strip the artist prefix first, so
        // the title compares clean; the channel name counts as
        // the artist when it contains the track's artist.
        // `sameRecording` then checks title + artist set +
        // version tags + duration within `max(3s, 2%)`.
        let verified = candidates.first { candidate in
            var title = candidate.title
            if let artist = track.artist, !artist.isEmpty,
               title.lowercased().hasPrefix(artist.lowercased() + " - ") {
                title = String(title.dropFirst(artist.count + 3))
            }
            var artist = candidate.artist
            if let trackArtist = track.artist, !trackArtist.isEmpty,
               let channel = candidate.artist,
               MusicMatching.normalize(channel).contains(MusicMatching.normalize(trackArtist)) {
                artist = trackArtist
            }
            let cleaned = PlaylistTrack(
                videoId: candidate.videoId, title: title, artist: artist,
                durationSeconds: candidate.durationSeconds, coverURLString: nil, source: .youtube)
            return MusicMatching.sameRecording(cleaned, track) != nil
        }
        let chosen = verified ?? first
        spotifyMatchUnverified = verified == nil
        if verified == nil {
            log("Spotify match unverified for '\(track.title)' — playing first result \(first.videoId)")
        }
        resolvedVideoIDs[track.videoId] = chosen.videoId
        return chosen.videoId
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
        dropPrepared()
        dropIncoming()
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
            launchLoad()
            return
        }
        guard var queue else { return }
        // "End of Song" sleep mode (Yingxia `SleepTimer.endsWithItem`,
        // `SleepTimer.swift:128-175`): the song that just ended was
        // the last one — cue the next song and stop there, so the
        // listener wakes to it at its start instead of mid-song
        // (`cueNext` + `stopAtEndOfItem`). The cued track stays in
        // the queue and the saved point, so Continue offers it.
        if sleepEndsWithItem {
            sleepEndsWithItem = false
            if queue.next() != nil {
                self.queue = queue
                currentTime = 0
                saveResumePoint(force: true)
            }
            stop()
            return
        }
        if queue.repeatMode == .one {
            seek(to: 0)
            player.play()
            isPlaying = true
            // The same track plays again: its play is recorded
            // again on the next first `.playing` (G14).
            recordedPlay = false
            return
        }
        guard queue.next() != nil else {
            // The queue is over: pause at the start of the last
            // track and save that as the resume point, so stopping
            // now offers Continue from the top of the last track
            // (Yingxia `songEnded` `.stop`,
            // `MusicPlaybackSession.swift:1170-1174` — phase
            // paused, seek to 0, save the point).
            player.pause()
            isPlaying = false
            seek(to: 0)
            saveResumePoint(force: true)
            updateNowPlaying()
            self.queue = queue
            return
        }
        self.queue = queue
        launchLoad()
    }

    // MARK: - Now Playing (MPNowPlayingInfoCenter / MPRemoteCommandCenter)

    /// One-time audio session setup, mirroring the upstream
    /// MusicPlugin: playback category + default mode, activated so the
    /// system treats this as media playback (background audio + Now
    /// Playing surface). A failure only logs — playback itself must
    /// never crash because the session refused. The configured flag
    /// is set only on success (1.0.12): setting it before the try
    /// meant one failed activation (e.g. a call holding the
    /// session) silently disabled every later retry.
    private func configureAudioSession() {
        guard !audioSessionConfigured else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            audioSessionConfigured = true
            log("Audio session configured: playback category")
        } catch {
            log("Audio session setup failed: \(error.localizedDescription)")
        }
    }

    /// Push the current track + position to the lock screen / Control
    /// Center / Dynamic Island. No-ops when nothing is playing.
    private func updateNowPlaying() {
        // Remote-command state rides along (Yingxia
        // `MusicRemoteControl.swift:177-230`): Next/Previous grey
        // out at the ends of the list, and the lock screen shows
        // the real repeat / shuffle mode. This runs even with no
        // track, so a stopped player leaves no stale state.
        let center = MPRemoteCommandCenter.shared()
        center.nextTrackCommand.isEnabled = queue?.hasNext ?? false
        center.previousTrackCommand.isEnabled = queue?.hasPrevious ?? false
        switch queue?.repeatMode {
        case .one: center.changeRepeatModeCommand.currentRepeatType = .one
        case .all: center.changeRepeatModeCommand.currentRepeatType = .all
        default: center.changeRepeatModeCommand.currentRepeatType = .off
        }
        center.changeShuffleModeCommand.currentShuffleType = (queue?.isShuffling == true) ? .items : .off
        guard let track = currentTrack else { return }
        // The lock screen duration is the trusted length: when the
        // listing has none (live video, or a Spotify track before its
        // match resolves), use the resolved video's true length.
        var infoTrack: PlaylistTrack
        if track.durationSeconds == nil, let trusted = trustedDuration {
            infoTrack = PlaylistTrack(
                videoId: track.videoId, title: track.title, artist: track.artist,
                durationSeconds: trusted, coverURLString: track.coverURLString, source: track.source)
        } else {
            infoTrack = track
        }
        // "Lyrics in Now Playing" (Yingxia `MusicRemoteControl`,
        // #5249): when on and the loaded lyric is synced, the
        // line being sung takes the title's place, the song title
        // drops to the artist slot, and the artist line becomes
        // the album — the same swap Yingxia writes
        // (`MPMediaItemPropertyTitle: line`, artist: track
        // title, album: artist line). Between lines, or with no
        // synced lyric, the info is the plain track.
        var infoAlbumTitle = playlist?.title
        if settingsStore?.settings.lyricsInNowPlaying == true,
           let lyrics = lyricsStore?.lyrics, lyrics.synced,
           let index = lyrics.lineIndex(at: currentTime + (lyricsStore?.timeOffset ?? 0)),
           lyrics.lines.indices.contains(index) {
            let line = lyrics.lines[index].text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty {
                infoTrack = PlaylistTrack(
                    videoId: track.videoId, title: line, artist: track.title,
                    durationSeconds: infoTrack.durationSeconds, coverURLString: track.coverURLString, source: track.source)
                infoAlbumTitle = track.displayArtist
            }
        }
        var info = nowPlayingInfo(
            for: infoTrack,
            albumTitle: infoAlbumTitle,
            elapsedSeconds: currentTime,
            // The island / status bar follows the rate: report
            // playing while the player is buffering the next
            // stretch (`waitingToPlayAtSpecifiedRate`) as well as
            // while it is actually playing — a buffering stall
            // must not end the Now Playing activity (1.0.12).
            // A real pause still reports 0.
            playbackRate: (isPlaying || player.timeControlStatus == .waitingToPlayAtSpecifiedRate) ? 1.0 : 0.0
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

    // MARK: - Now Playing presentation + video player
    //
    // Video is an explicit action, not automatic: "Play Video" in
    // Now Playing (button + menu item) opens a full-screen video
    // player with ONE URL — the track's HLS master, which carries
    // H.264 video variants plus AAC audio, so AVPlayer plays it
    // directly with adaptive quality. No AVMutableComposition: the
    // 1.0.2/1.0.3 composition of a video-only itag with itag-140
    // audio was deleted in 1.0.4 after verifying live that the
    // master carries video (see VERIFICATION.md §12).
    //
    // The open follows Yingxia's MusicVideoViews pattern: Now
    // Playing closes first, then the video player opens after a
    // short delay so the two presentations never overlap. Closing
    // the video player swaps back to the audio-only item at the
    // same position and keeps playing.

    /// "3/12" for the Now Playing subtitle (Yingxia's queue line);
    /// nil for a one-track queue.
    public var queuePositionText: String? {
        guard let queue, queue.tracks.count > 1 else { return nil }
        let position = queue.queuePosition
        return "\(position.index)/\(position.total)"
    }

    /// Audio quality label for the Now Playing status row
    /// ("HLS" / "itag 140" for YouTube tracks; the channel upstream
    /// — e.g. "vkeys · QQ" — for sourced tracks); nil while nothing
    /// is resolved.
    public var audioSourceLabel: String? {
        resolvedChannelLabel ?? resolvedMedia?.audio.label
    }

    /// Whether the playing track's length is unconfirmed (Yingxia `MusicResolution.completeness(duration:expected:)`,
    /// `Sources/TVCore/MusicResolution.swift:60-63` — `.unknown` when either side is unknown): the listed duration
    /// is missing while audio is resolved. Only the expected-unknown half is ported: Aloha has no probed duration
    /// at play time (`MusicProber.probe` only verifies pass/fail), and `player.duration` is the listed duration
    /// itself (`trustedDuration`), so it cannot serve as the probed one — that check would be circular. Shown as
    /// "· Length unconfirmed" after the format label in the panel status row.
    public var isLengthUnconfirmed: Bool {
        audioSourceLabel != nil && currentTrack?.durationSeconds == nil
    }

    /// The playing channel's credit line for the Now Playing status
    /// row (Yingxia `MusicNowPlaying.source`,
    /// `MusicPlayerViews.swift:178-182`: a channel that asks to be
    /// named when its audio plays). The succeeded resolve attempt is
    /// the channel now playing (see `ChannelsSheet`); its
    /// subscription channel carries the credit, if any. nil when
    /// nothing is resolved, the track failed, or the channel asks
    /// for no credit — YouTube / Spotify tracks have no channel, so
    /// they never show one, as in Yingxia.
    public var currentChannelCredit: String? {
        guard errorKey == nil else { return nil }
        guard let attempt = channelAttempts.first(where: {
            if case .succeeded = $0.outcome { return true }
            return false
        }),
        let channel = subscription?.listing.channels.first(where: { $0.id == attempt.provider }) else {
            return nil
        }
        let language = LanguageManager.isCurrentlyEnglish() ? "en" : "zh-Hans"
        return channel.credit(languageCode: language)
    }

    /// Close it from the chevron button.
    public func closeNowPlaying() {
        nowPlayingPresented = false
    }

    /// Open the full-screen video player for the current track.
    /// No HLS master (or nothing resolved yet while the track is
    /// still resolving) -> the "video unavailable" message in Now
    /// Playing and the audio keeps playing.
    public func openVideoPlayer() {
        // Still resolving: stay silent — there is nothing to
        // report yet, and the media will be in shortly.
        guard let media = resolvedMedia else { return }
        openVideoPlayer(with: media)
    }

    /// Look up the current track's music video (1.0.114), as
    /// Yingxia's `MusicVideoLookup` does whenever the track
    /// changes (`App/MusicVideoViews.swift:25-40`): nil while
    /// looking and when there is none, so the menu item appears
    /// only once a video is found. Aloha's finder is the same
    /// search + resolve `openMusicVideo` always did — "<title>
    /// <artist> MV" on YouTube, then its HLS master — run
    /// ahead of the tap instead of after it; a video whose
    /// media will not resolve counts as not found, so the item
    /// never promises a video that then fails to open. Run
    /// from Now Playing's `.task(id:)`, so a track change or
    /// the page closing cancels the lookup.
    public func lookupMusicVideoForCurrentTrack() async {
        guard let track = currentTrack, showsMVAction else {
            foundMusicVideoTrackId = nil
            foundMusicVideoMedia = nil
            return
        }
        if foundMusicVideoTrackId == track.videoId { return }
        foundMusicVideoTrackId = nil
        foundMusicVideoMedia = nil
        let query = [track.title, track.artist, "MV"].compactMap { $0 }.joined(separator: " ")
        guard let videoId = try? await client.searchVideo(query: query),
              !Task.isCancelled, currentTrack?.videoId == track.videoId,
              let media = try? await client.resolveMedia(videoId: videoId, preferHighQuality: preferHighQuality),
              !Task.isCancelled, currentTrack?.videoId == track.videoId else { return }
        foundMusicVideoMedia = media
        foundMusicVideoTrackId = track.videoId
    }

    /// Play the music video for a sourced track: the one the
    /// lookup found, opened through the same delayed-open
    /// path; with none found yet (a row menu starting the song
    /// first, where no lookup has run), search YouTube for
    /// "<title> <artist> MV" and resolve its HLS master as
    /// before. Closing swaps back to the saved audio item.
    public func openMusicVideo() {
        guard let track = currentTrack, showsMVAction else { return }
        videoErrorKey = nil
        if foundMusicVideoTrackId == track.videoId, let media = foundMusicVideoMedia {
            mvMedia = media
            openVideoPlayer(with: media)
            return
        }
        let query = [track.title, track.artist, "MV"].compactMap { $0 }.joined(separator: " ")
        Task {
            guard let videoId = try? await client.searchVideo(query: query) else {
                videoErrorKey = "nowplaying.videoUnavailable"
                return
            }
            guard let media = try? await client.resolveMedia(videoId: videoId, preferHighQuality: preferHighQuality) else {
                videoErrorKey = "nowplaying.videoUnavailable"
                return
            }
            foundMusicVideoMedia = media
            foundMusicVideoTrackId = track.videoId
            mvMedia = media
            openVideoPlayer(with: media)
        }
    }

    /// The delayed open shared by the track's own video and by an
    /// MV: Now Playing closes first; the video player opens after
    /// the dismissal finishes, so the presentations never overlap
    /// (Yingxia's playMusicVideo does the same 700 ms wait; 500 ms
    /// is enough for our cover animation).
    private func openVideoPlayer(with media: ResolvedMedia) {
        guard let masterURL = media.hlsMasterURL else {
            videoErrorKey = "nowplaying.videoUnavailable"
            return
        }
        videoErrorKey = nil
        nowPlayingPresented = false
        videoOpenGeneration += 1
        let generation = videoOpenGeneration
        let track = currentTrack
        // Remember the audio item so closing swaps back to it. A
        // sourced track has no resolvedMedia to rebuild from, so
        // the MV path depends on this; the YouTube path keeps its
        // rebuild fallback below.
        if audioItemBeforeVideo == nil { audioItemBeforeVideo = player.currentItem }
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            // A track change, a stop, or a close while waiting
            // invalidates this open — never swap an old track's
            // master in under a new track.
            guard generation == videoOpenGeneration,
                  let track, currentTrack?.videoId == track.videoId else { return }
            let position = currentTime
            // (1.0.106) The video is HLS and carries no sound tap;
            // the audio item (and its tap) is kept for the swap
            // back, but a crossfade tail/incoming cannot run
            // under it.
            self.endTail(quick: true)
            self.dropIncoming()
            let item = AVPlayerItem(url: masterURL)
            player.replaceCurrentItem(with: item)
            hasSynthesizedEnd = false
            endStallTask?.cancel()
            endStallTask = nil
            wasWaitingAtEnd = false
            if position > 0 {
                await player.seek(to: CMTime(seconds: position, preferredTimescale: 600))
            }
            player.play()
            isPlaying = true
            videoPresented = true
            updateNowPlaying()
            log("Video player opened for \(track.videoId) (HLS master, at \(Int(position))s)")
        }
    }

    /// Close the video player and swap back to the audio-only item
    /// at the same position. Playback continues.
    public func closeVideoPlayer() {
        videoOpenGeneration += 1
        videoPresented = false
        let position = currentTime
        if let audioItem = audioItemBeforeVideo {
            audioItemBeforeVideo = nil
            mvMedia = nil
            player.replaceCurrentItem(with: audioItem)
            hasSynthesizedEnd = false
            endStallTask?.cancel()
            endStallTask = nil
            wasWaitingAtEnd = false
            if position > 0 {
                player.seek(to: CMTime(seconds: position, preferredTimescale: 600))
            }
            if isPlaying { player.play() }
            updateNowPlaying()
            return
        }
        guard let media = resolvedMedia, let track = currentTrack else { return }
        let item = AVPlayerItem(url: media.audio.url)
        observeItemStatus(item, run: playGeneration)
        let deferred = attachSound(to: item, track: track, duration: trustedDuration, url: media.audio.url, run: playGeneration)
        player.replaceCurrentItem(with: item)
        hasSynthesizedEnd = false
        endStallTask?.cancel()
        endStallTask = nil
        wasWaitingAtEnd = false
        if position > 0 {
            player.seek(to: CMTime(seconds: position, preferredTimescale: 600))
        }
        if isPlaying, !deferred { player.play() }
        updateNowPlaying()
    }

    /// Wire the lock screen / headset / Control Center commands to the
    /// existing playback methods. Registered once in init; the tokens
    /// are removed by `PlayerObservationTokens.deinit` when the view
    /// model is released (see that class — never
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

        // Enabled explicitly (1.0.12): the system only treats the
        // app as the Now Playing app while at least one command
        // is enabled; relying on the addTarget default is what
        // the upstream MusicPlugin avoids by registering the
        // same way. The full set is Yingxia's
        // (`MusicRemoteControl.swift:177-230`): play, pause,
        // togglePlayPause, next, previous, changeRepeatMode,
        // changeShuffleMode, changePlaybackPosition. The
        // next/previous enabled state and the current
        // repeat/shuffle types are refreshed on every
        // `updateNowPlaying()` — the lock screen then greys Next
        // out at the end of the list and shows the real repeat
        // / shuffle state instead of a stale one.
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = true
        center.previousTrackCommand.isEnabled = true
        center.changeRepeatModeCommand.isEnabled = true
        center.changeShuffleModeCommand.isEnabled = true
        center.changePlaybackPositionCommand.isEnabled = true
        observationTokens.remoteCommandTokens.append((center.playCommand, center.playCommand.addTarget(handler: { [weak self] (_: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus in
            guard let self else { return .commandFailed }
            Task { @MainActor in self.resume() }
            return .success
        })))
        observationTokens.remoteCommandTokens.append((center.pauseCommand, center.pauseCommand.addTarget(handler: { [weak self] (_: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus in
            guard let self else { return .commandFailed }
            Task { @MainActor in self.pause() }
            return .success
        })))
        observationTokens.remoteCommandTokens.append((center.togglePlayPauseCommand, center.togglePlayPauseCommand.addTarget(handler: { [weak self] (_: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus in
            guard let self else { return .commandFailed }
            Task { @MainActor in self.togglePlayPause() }
            return .success
        })))
        observationTokens.remoteCommandTokens.append((center.nextTrackCommand, center.nextTrackCommand.addTarget(handler: { [weak self] (_: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus in
            guard let self else { return .commandFailed }
            guard self.queue?.hasNext == true else { return .noSuchContent }
            Task { @MainActor in self.nextTrack() }
            return .success
        })))
        observationTokens.remoteCommandTokens.append((center.previousTrackCommand, center.previousTrackCommand.addTarget(handler: { [weak self] (_: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus in
            guard let self else { return .commandFailed }
            guard self.queue?.hasPrevious == true else { return .noSuchContent }
            Task { @MainActor in self.previousTrack() }
            return .success
        })))
        observationTokens.remoteCommandTokens.append((center.changeRepeatModeCommand, center.changeRepeatModeCommand.addTarget(handler: { [weak self] (commandEvent: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus in
            guard let self else { return .commandFailed }
            guard let event = commandEvent as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
            let mode: RepeatMode
            switch event.repeatType {
            case .off: mode = .off
            case .one: mode = .one
            case .all: mode = .all
            @unknown default: return .commandFailed
            }
            Task { @MainActor in
                self.setRepeatMode(mode)
                self.updateNowPlaying()
            }
            return .success
        })))
        observationTokens.remoteCommandTokens.append((center.changeShuffleModeCommand, center.changeShuffleModeCommand.addTarget(handler: { [weak self] (commandEvent: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus in
            guard let self else { return .commandFailed }
            guard let event = commandEvent as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
            let enabled: Bool
            switch event.shuffleType {
            case .off: enabled = false
            case .items: enabled = true
            @unknown default: return .commandFailed
            }
            Task { @MainActor in
                guard var queue = self.queue else { return }
                queue.setShuffling(enabled)
                self.queue = queue
                self.updateNowPlaying()
            }
            return .success
        })))
        observationTokens.remoteCommandTokens.append((center.changePlaybackPositionCommand, center.changePlaybackPositionCommand.addTarget(handler: { [weak self] (commandEvent: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus in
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
        // (1.0.81) A cached song's own cover file first — Yingxia
        // `PosterLoader` (`App/GlassKit.swift:1471`): "Saved songs
        // keep their covers, for listening with no connection."
        if let local = localCoverURL(for: track),
           let data = try? Data(contentsOf: local),
           let image = UIImage(data: data) {
            let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            artworkCache[track.videoId] = artwork
            if currentTrack?.videoId == track.videoId {
                updateNowPlaying()
            }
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

// MARK: - HLS download helpers (1.0.79)
//
// Shared by the four workers of `downloadHLS`'s task group: a lock
// each, so the workers need no `await` to count bytes or take the
// next part, and no MainActor state is touched off the main actor
// (the queue's `report` is only called from `downloadHLS` itself).

/// Bytes landed for one HLS download.
private final class HLSByteCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64 = 0

    func add(_ count: Int64) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        value += count
        return value
    }

    func total() -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// Parts handed out one at a time to the four workers — Yingxia
/// `WorkQueue` (`Sources/TVCore/DownloadTransfer.swift:1286-1328`).
private final class HLSWorkQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var parts: [HLSPlaylist.Part]
    private var position = 0

    init(parts: [HLSPlaylist.Part]) { self.parts = parts }

    func next() -> HLSPlaylist.Part? {
        lock.lock()
        defer { lock.unlock() }
        guard position < parts.count else { return nil }
        defer { position += 1 }
        return parts[position]
    }
}

/// The next song's player, item and tap, made before a crossfade
/// (Yingxia `MusicCrossfadeHandoff`,
/// `App/MusicPlaybackSession.swift:1870-1891`). The payload is
/// Aloha's counterpart of Yingxia's selection: what the branch
/// that would have loaded the song sets on the player.
@MainActor private final class MusicCrossfadeHandoff {
    enum Payload {
        case local((url: URL, candidate: DownloadCandidate, probe: DownloadProbe))
        case own(ResolvedSourceStream)
        case media(ResolvedMedia)
        case source(ResolvedSource)
    }

    let trackID: String
    let payload: Payload
    let player: AVPlayer
    let item: AVPlayerItem
    let tap: MusicAudioTap
    let url: URL
    /// The tap is on, so the song can fade in.
    var ready = false
    var task: Task<Void, Never>?
    /// Set when the fade starts: its length, and the outgoing
    /// song's tap.
    var fading = 0.0
    var outgoing: MusicAudioTap?

    init(trackID: String, payload: Payload, player: AVPlayer, item: AVPlayerItem,
         tap: MusicAudioTap, url: URL) {
        self.trackID = trackID
        self.payload = payload
        self.player = player
        self.item = item
        self.tap = tap
        self.url = url
    }
}
