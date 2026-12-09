import SwiftUI
import UIKit

/// Which sheet the "..." menu opens, owned by `NowPlayingView` (not by the menu itself).
enum MoreMenuSheet: Identifiable {
    case songInfo
    case lyricsEditor
    case lyricsTiming
    case channels

    var id: Self { self }
}

/// The "..." menu as a real UIKit menu (1.0.44).
///
/// Why UIKit, not SwiftUI `Menu` — the root cause, proven on device twice (Jack 2026-12-08 19:06 HST:
/// the menu still flickers/refreshes while playing and cannot scroll on 1.0.43):
///
/// SwiftUI's `Menu` rebuilds its presented `UIMenu` whenever the enclosing view body re-runs, no matter
/// what the content view does. The 1.0.40 standalone view didn't stop it and the 1.0.42 `Equatable` gate
/// didn't stop it either — both "fixed", both still flickered on device. The gate could not be the
/// mechanism: every `==` input is provably stable on a 0.5s tick (`PlaylistTrack` is an immutable struct,
/// `currentTrack` is only reassigned on track change, the `onAddToPlaylist`/`onViewArtist`/`onViewAlbum`
/// closures are stored optionals, every Bool is stable during playback, and the time observer only sets
/// `currentTime`/`duration`/`isPlaying`). What rebuilds is the `Menu` struct itself: its parent body
/// re-runs twice a second while playing, SwiftUI hands the system a fresh menu, and the presented menu
/// rebuilds and scrolls back to the top. No content-view gate can stop that — the menu has to leave the
/// ticking hierarchy entirely.
///
/// A `UIButton`'s `menu` is a UIKit object SwiftUI never touches: this representable builds it once in
/// `makeUIView` and only re-assigns `button.menu` when a snapshot of the menu's real inputs actually
/// changes (`updateUIView` runs on every tick, but a tick changes none of them, so an open menu is never
/// rebuilt). The sheets the menu opens live on `NowPlayingView` via `MoreMenuSheet`, because a UIKit menu
/// has no SwiftUI `@State` of its own.
struct StableMoreMenuButton: UIViewRepresentable {
    /// The player, for actions and snapshots only — never observed: this view has no `@ObservedObject`,
    /// so its own body never re-runs on playback ticks; only `updateUIView` runs, and it does nothing
    /// when the snapshot is unchanged.
    let player: PlayerViewModel
    let labelStyle: LabelStyle
    @Binding var sheet: MoreMenuSheet?

    /// The skin's own "..." button look (Yingxia's sizes).
    enum LabelStyle: Equatable {
        /// Standard: 20pt when a panel is open, 22pt otherwise, in a 40pt white-0.16 circle.
        case standard(compact: Bool)
        /// Glass: 17pt (the skin frames it 34pt).
        case glass
        /// Studio: 15pt (the skin frames it 36pt).
        case studio
        /// Turntable: 17pt (the skin frames it 40pt).
        case turntable
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.showsMenuAsPrimaryAction = true
        button.tintColor = .white
        context.coordinator.player = player
        context.coordinator.sheet = $sheet
        applyAppearance(button, labelStyle: labelStyle)
        context.coordinator.lastLabelStyle = labelStyle
        let snapshot = MoreMenuSnapshot(player: player, labelStyle: labelStyle)
        context.coordinator.lastSnapshot = snapshot
        button.menu = buildMenu(snapshot, coordinator: context.coordinator)
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        let coordinator = context.coordinator
        // The binding is refreshed every call: the struct is recreated on every parent re-render, and
        // the coordinator outlives any one copy, so a stored binding would go stale.
        coordinator.player = player
        coordinator.sheet = $sheet
        // The label style changes only when a panel opens/closes (standard compact) — never while the
        // menu itself is open — so re-applying the appearance here cannot disturb a presented menu.
        if coordinator.lastLabelStyle != labelStyle {
            coordinator.lastLabelStyle = labelStyle
            applyAppearance(button, labelStyle: labelStyle)
        }
        // The proof, in one compare: a 0.5s playback tick changes NONE of these fields (see
        // `MoreMenuSnapshot`), so the menu object is never re-assigned while playing.
        let snapshot = MoreMenuSnapshot(player: player, labelStyle: labelStyle)
        guard coordinator.lastSnapshot != snapshot else { return }
        coordinator.lastSnapshot = snapshot
        button.menu = buildMenu(snapshot, coordinator: coordinator)
    }

    /// The button's look per skin. The size comes from the SwiftUI frame at the call site (40pt standard,
    /// 34pt glass, 36pt studio, 40pt turntable); only the glyph size and the standard circle live here.
    private func applyAppearance(_ button: UIButton, labelStyle: LabelStyle) {
        var config = UIButton.Configuration.plain()
        config.contentInsets = .zero
        switch labelStyle {
        case .standard(let compact):
            config.image = UIImage(
                systemName: "ellipsis",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: compact ? 20 : 22, weight: .bold))
            config.background.cornerRadius = 20
            config.background.backgroundColor = UIColor.white.withAlphaComponent(0.16)
        case .glass:
            config.image = UIImage(
                systemName: "ellipsis",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .bold))
        case .studio:
            config.image = UIImage(
                systemName: "ellipsis",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .bold))
        case .turntable:
            config.image = UIImage(
                systemName: "ellipsis",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .bold))
        }
        button.configuration = config
    }

    // MARK: - Menu construction

    /// Build the UIMenu for a snapshot: the same items, in the same order, as the old SwiftUI menu
    /// (`NowPlayingMoreMenu.content`, removed in 1.0.44). Actions always read the LIVE player, not the
    /// snapshot — the snapshot only decides which items exist and which carry a checkmark, so a tap acts
    /// on whatever is playing at tap time.
    private func buildMenu(_ snapshot: MoreMenuSnapshot, coordinator: Coordinator) -> UIMenu {
        guard snapshot.trackId != nil else { return UIMenu(children: []) }
        var trackActions: [UIMenuElement] = [
            coordinator.action(
                title: L.string(snapshot.isLiked ? "favorites.unlike" : "favorites.like"),
                image: snapshot.isLiked ? "heart.fill" : "heart") { $0.toggleLikeCurrentTrack() },
            coordinator.sheetAction(
                title: L.string("nowplaying.menu.songInfo"), image: "info.circle", sheet: .songInfo),
        ]
        if snapshot.hasAddToPlaylist {
            trackActions.append(coordinator.action(
                title: L.string("nowplaying.menu.addToPlaylist"), image: "plus") { player in
                    if let track = player.currentTrack { player.onAddToPlaylist?(track) }
                })
        }
        if snapshot.hasViewArtist {
            trackActions.append(coordinator.action(
                title: L.string("nowplaying.menu.viewArtist"), image: "person") { player in
                    if let track = player.currentTrack { player.onViewArtist?(track) }
                })
        }
        if snapshot.hasViewAlbum {
            trackActions.append(coordinator.action(
                title: L.string("nowplaying.menu.viewAlbum"), image: "square.stack") { player in
                    if let track = player.currentTrack { player.onViewAlbum?(track) }
                })
        }
        if snapshot.showsMVAction {
            trackActions.append(coordinator.action(
                title: L.string("nowplaying.playMV"), image: "music.note.tv",
                disabled: snapshot.isResolving) { $0.openMusicVideo() })
        }
        if snapshot.hasLyricsStore {
            // (1.0.40) This opens the per-track lyric editor, not Yingxia's "Choose Lyrics…" candidate
            // picker (`MusicLyricsPicker`) — the plugin has no candidate picker (see the 1.0.40 gap
            // note), so the item carries the editor's own title, not the picker's label.
            trackActions.append(coordinator.sheetAction(
                title: L.string("lyrics.editorTitle"), image: "text.quote", sheet: .lyricsEditor))
            if snapshot.hasSyncedLyrics {
                trackActions.append(coordinator.sheetAction(
                    title: L.string("nowplaying.lyricsTime"), image: "timer", sheet: .lyricsTiming))
            }
            if snapshot.lyricsContainChinese {
                trackActions.append(coordinator.action(
                    title: L.string("nowplaying.convertScript"), image: "character") { player in
                        player.lyricsStore?.useSimplifiedChinese.toggle()
                    })
            }
        }
        var playerControls: [UIMenuElement] = []
        if snapshot.showsVideoAction {
            playerControls.append(coordinator.action(
                title: L.string("nowplaying.menu.openInVideoPlayer"), image: "play.rectangle",
                disabled: snapshot.isResolving) { $0.openVideoPlayer() })
        }
        playerControls.append(coordinator.action(
            title: L.string("nowplaying.menu.download"), image: "arrow.down.circle",
            disabled: snapshot.isDownloading) { player in
                if let track = player.currentTrack {
                    Task { await player.download(track: track) }
                }
            })
        // "Channels" (Yingxia `MusicNowPlayingScreen.swift:327`): only for sourced tracks — YouTube /
        // Spotify tracks resolve through InnerTube, not the channel chain.
        if snapshot.showsChannelsAction {
            playerControls.append(coordinator.sheetAction(
                title: L.string("nowplaying.menu.channels"),
                image: "antenna.radiowaves.left.and.right", sheet: .channels))
        }
        playerControls.append(repeatPicker(snapshot: snapshot, coordinator: coordinator))
        playerControls.append(stylePicker(snapshot: snapshot, coordinator: coordinator))
        playerControls.append(sleepTimerMenu(coordinator: coordinator))
        playerControls.append(coordinator.action(
            title: L.string("player.stop"), image: "xmark", attributes: .destructive) { $0.stop() })
        // Yingxia's Divider sits between the two groups — after the track actions, before the player
        // controls (`MusicNowPlayingScreen.swift:324`): two inline groups render exactly that separator.
        return UIMenu(children: [
            UIMenu(options: .displayInline, children: trackActions),
            UIMenu(options: .displayInline, children: playerControls),
        ])
    }

    /// Yingxia's `MusicRepeatPicker`: each row is a Label with the mode's symbol
    /// (`MusicRepeatMode.symbol`: "repeat" except One's "repeat.1", `Sources/TVCore/MusicQueue.swift:155`).
    private func repeatPicker(snapshot: MoreMenuSnapshot, coordinator: Coordinator) -> UIMenu {
        let modes: [(RepeatMode, String, String)] = [
            (.off, "nowplaying.repeat.off", "repeat"),
            (.all, "nowplaying.repeat.all", "repeat"),
            (.one, "nowplaying.repeat.one", "repeat.1"),
        ]
        return UIMenu(
            title: L.string("nowplaying.menu.repeat"),
            options: .singleSelection,
            children: modes.map { mode, key, image in
                coordinator.action(
                    title: L.string(key), image: image,
                    state: snapshot.repeatMode == mode ? .on : .off) { $0.setRepeatMode(mode) }
            })
    }

    private func stylePicker(snapshot: MoreMenuSnapshot, coordinator: Coordinator) -> UIMenu {
        UIMenu(
            title: L.string("nowplaying.menu.playerStyle"),
            options: .singleSelection,
            children: PlayerStyle.allCases.map { style in
                coordinator.action(
                    title: playerStyleName(style),
                    state: snapshot.presentedStyle == style ? .on : .off) { $0.setPlayerStyle(style) }
            })
    }

    private func sleepTimerMenu(coordinator: Coordinator) -> UIMenu {
        let minutes: [(Int, String)] = [
            (15, "nowplaying.sleep.15"), (30, "nowplaying.sleep.30"), (45, "nowplaying.sleep.45"),
            (60, "nowplaying.sleep.60"), (90, "nowplaying.sleep.90"),
        ]
        var children: [UIMenuElement] = minutes.map { value, key in
            coordinator.action(title: L.string(key)) { $0.setSleepTimer(minutes: value) }
        }
        children.append(coordinator.action(title: L.string("nowplaying.sleep.endOfSong")) {
            $0.setSleepTimerEndOfSong()
        })
        children.append(coordinator.action(title: L.string("nowplaying.sleep.off")) {
            $0.setSleepTimer(minutes: nil)
        })
        return UIMenu(title: L.string("nowplaying.menu.sleepTimer"), children: children)
    }

    private func playerStyleName(_ style: PlayerStyle) -> String {
        switch style {
        case .standard: return L.string("settings.playerStyle.standard")
        case .glass: return L.string("settings.playerStyle.glass")
        case .studio: return L.string("settings.playerStyle.studio")
        case .turntable: return L.string("settings.playerStyle.turntable")
        }
    }

    // MARK: - Coordinator

    final class Coordinator {
        weak var player: PlayerViewModel?
        var sheet: Binding<MoreMenuSheet?> = .constant(nil)
        var lastSnapshot: MoreMenuSnapshot?
        var lastLabelStyle: LabelStyle?

        /// An action that runs `handler` on the live player at tap time. The player is weak: if it is
        /// gone, the tap is a no-op instead of a crash.
        func action(
            title: String, image: String? = nil, state: UIMenuElement.State = .off,
            attributes: UIMenuElement.Attributes = [], disabled: Bool = false,
            handler: @escaping (PlayerViewModel) -> Void
        ) -> UIAction {
            UIAction(title: title, image: image.map { UIImage(systemName: $0) },
                     attributes: disabled ? attributes.union(.disabled) : attributes,
                     state: state) { [weak self] _ in
                guard let player = self?.player else { return }
                handler(player)
            }
        }

        /// An action that opens one of the parent-owned sheets.
        func sheetAction(title: String, image: String, sheet: MoreMenuSheet) -> UIAction {
            UIAction(title: title, image: UIImage(systemName: image)) { [weak self] _ in
                self?.sheet.wrappedValue = sheet
            }
        }
    }
}

/// Everything the "..." menu shows, snapshotted from the player. The proof that a playback tick cannot
/// rebuild the menu: NONE of these fields can change on a 0.5s tick —
/// - `trackId` / `trackSource`: `currentTrack` is only reassigned on a track change
///   (`PlayerViewModel.swift:633, 780, 874`); `PlaylistTrack` is an immutable struct
///   (`Models.swift:45`), so no field of a playing track mutates.
/// - `isLiked`: only `toggleLikeCurrentTrack` changes it.
/// - `hasAddToPlaylist` / `hasViewArtist` / `hasViewAlbum`: the three callbacks are set once when the
///   module wires the player; their nil-ness never flips during playback.
/// - `hasLyricsStore` / `hasSyncedLyrics` / `lyricsContainChinese`: set when a track's lyrics load,
///   never while it plays.
/// - `isResolving` / `isDownloading`: resolution and download state; neither flips on a time tick.
/// - `repeatMode` / `presentedStyle`: only the menu's own pickers (or settings) change them.
/// - `labelStyle`: fixed per skin; only the standard compact flag flips, when a panel opens/closes.
/// The time observer (`PlayerViewModel.swift:282-299`) only sets `currentTime`, `duration`, `isPlaying`
/// and calls `saveResumePoint(force: false)` — none of which appear here. So `updateUIView`'s
/// `guard lastSnapshot != snapshot` is false on every tick, `button.menu` is never re-assigned, and an
/// open menu is never rebuilt while playing.
struct MoreMenuSnapshot: Equatable {
    let trackId: String?
    let trackSource: PlaylistSource?
    let isLiked: Bool
    let hasAddToPlaylist: Bool
    let hasViewArtist: Bool
    let hasViewAlbum: Bool
    let hasLyricsStore: Bool
    let hasSyncedLyrics: Bool
    let lyricsContainChinese: Bool
    let isResolving: Bool
    let isDownloading: Bool
    let repeatMode: RepeatMode
    let presentedStyle: PlayerStyle
    let labelStyle: StableMoreMenuButton.LabelStyle

    init(player: PlayerViewModel, labelStyle: StableMoreMenuButton.LabelStyle) {
        let track = player.currentTrack
        self.trackId = track?.videoId
        self.trackSource = track?.effectiveSource
        self.isLiked = player.isCurrentTrackLiked
        self.hasAddToPlaylist = player.onAddToPlaylist != nil
        self.hasViewArtist = player.onViewArtist != nil
        self.hasViewAlbum = player.onViewAlbum != nil
        self.hasLyricsStore = player.lyricsStore != nil
        self.hasSyncedLyrics = player.lyricsStore?.hasSyncedLyrics == true
        self.lyricsContainChinese = player.lyricsStore?.lyricsContainChinese == true
        self.isResolving = player.isResolving
        self.isDownloading = player.isDownloading
        self.repeatMode = player.queue?.repeatMode ?? .off
        self.presentedStyle = player.presentedStyle
        self.labelStyle = labelStyle
    }

    /// Whether the "Play MV" action applies to the current track: sourced tracks are audio-only, so their
    /// video is the artist's music video found on YouTube — the same rule as
    /// `PlayerViewModel.showsMVAction` (PlayerViewModel.swift:959), read from the snapshotted track.
    var showsMVAction: Bool {
        guard let trackSource else { return false }
        switch trackSource {
        case .qq, .netease, .kuwo, .migu, .ext: return true
        case .youtube, .spotify: return false
        }
    }

    /// Whether the "Channels" action applies: only sourced tracks go through the channel chain (YouTube /
    /// Spotify resolve through InnerTube) — the same rule as `showsMVAction`.
    var showsChannelsAction: Bool { showsMVAction }

    /// Whether the "Open in Video Player" action applies: YouTube / Spotify tracks already have their own
    /// video — the same rule as `PlayerViewModel.showsVideoAction` (PlayerViewModel.swift:949).
    var showsVideoAction: Bool {
        trackSource == .youtube || trackSource == .spotify
    }
}
