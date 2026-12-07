// MARK: - Full-screen Now Playing (1.0.9 rewrite, Yingxia §3)
//
// Standard page after Yingxia `MusicNowPlayingScreen` (GPL-3.0 —
// structure studied and adapted; this plugin is AGPL-3.0):
//   - Full-screen presentation via `fullScreenCover` (no iOS 26
//     zoom transition — deployment target is iOS 16).
//   - Portrait, 28pt side margins, top to bottom: chevron-down
//     close (40pt circle) + centre grabber; square cover (spring
//     to 0.84x on pause, `matchedGeometryEffect` to 64pt beside
//     the title while a panel is open); title row (title .title3
//     bold + artist .title3 grey, heart + "..." menu right);
//     thin scrubber (7pt, 12pt while dragging); fixed 26pt
//     status row (failure amber / "finding best channel" / sleep
//     badge + repeat button, Off = two hand-drawn right arrows);
//     84pt transport row; 40pt volume row (hidden 1x1
//     MPVolumeView really changes the system volume); 50pt bottom
//     bar (lyrics / AirPlay / Up Next, three equal parts).
//   - Background: blurred cover, slow breathing, average-cover
//     colour gradient (black mix 0.2 top → 0.62 bottom). The whole
//     page is forced dark with white foreground.
//   - Lyrics / Up Next panels replace the cover position; the
//     cover shrinks to the title row. Landscape
//     (`verticalSizeClass == .compact`) is two columns: cover
//     full height left, title + controls right, panels in the
//     right column.
//   - Skins (glass / studio / turntable) live in
//     MusicPlayerSkins.swift; this file keeps the standard page
//     plus the shared subviews the skins reuse (SeekBar,
//     VolumeBar, AirPlayButton, UpNextPanelView).
//
// Sizing is relative — no fixed widths — so it fits all six
// iPhone Duo morphologies. PlayerViewModel stays the single
// source of truth; this view only reads and sends commands.

import SwiftUI
import UIKit
import AVFoundation
import AVKit
import MediaPlayer

struct NowPlayingView: View {
    @ObservedObject var player: PlayerViewModel

    /// Which panel replaces the cover position (none = cover).
    private enum Panel {
        case none
        case lyrics
        case upNext
    }

    @State private var panel: Panel = .none
    @State private var showingLyricsEditor = false
    @State private var showingLyricsTiming = false
    @State private var showingSongInfo = false
    @State private var breathing = false
    @StateObject private var averageColor = CoverAverageColor()
    @Namespace private var coverNamespace

    var body: some View {
        GeometryReader { geo in
            ZStack {
                standardBackground
                content(geo: geo)
            }
        }
        .preferredColorScheme(.dark)
        .foregroundStyle(.white)
        .interactiveDismissDisabled(player.presentedStyle == .turntable)
        .overlay(alignment: .top) {
            refusalToast
        }
        .sheet(isPresented: $showingLyricsEditor) {
            if let track = player.currentTrack, let store = player.lyricsStore {
                LyricsEditorView(store: store, track: track)
            }
        }
        .sheet(isPresented: $showingLyricsTiming) {
            if let store = player.lyricsStore {
                LyricsTimeAdjustView(store: store)
            }
        }
        .sheet(isPresented: $showingSongInfo) {
            SongInfoSheet(player: player)
        }
        .onAppear {
            averageColor.load(url: player.currentTrack?.coverURL)
            withAnimation(.easeInOut(duration: 6).repeatForever(autoreverses: true)) {
                breathing = true
            }
        }
        .onChange(of: player.currentTrack?.videoId) { _ in
            averageColor.load(url: player.currentTrack?.coverURL)
        }
    }

    // MARK: - Skin dispatch

    @ViewBuilder
    private func content(geo: GeometryProxy) -> some View {
        switch player.presentedStyle {
        case .standard:
            if geo.size.height < geo.size.width {
                landscapeContent(geo: geo)
            } else {
                portraitContent(geo: geo)
            }
        case .glass:
            GlassSkinView(player: player)
        case .studio:
            StudioSkinView(player: player)
        case .turntable:
            TurntableSkinView(player: player)
        }
    }

    // MARK: - Standard portrait

    private func portraitContent(geo: GeometryProxy) -> some View {
        let pad = EdgeInsets(
            top: geo.safeAreaInsets.top + 8,
            leading: geo.safeAreaInsets.leading + 28,
            bottom: geo.safeAreaInsets.bottom + 8,
            trailing: geo.safeAreaInsets.trailing + 28
        )
        let coverBox = min(
            geo.size.width - pad.leading - pad.trailing,
            geo.size.height * 0.42
        )
        return VStack(spacing: 0) {
            topBar
            Spacer(minLength: 8)
            panelOrCover(maxWidth: geo.size.width - pad.leading - pad.trailing, maxHeight: coverBox)
            Spacer(minLength: 12)
            titleRow
            SeekBar(player: player)
                .padding(.top, 16)
            statusRow
                .padding(.top, 6)
            transportRow
            VolumeBar()
            bottomBar
        }
        .padding(pad)
    }

    // MARK: - Standard landscape

    /// Two columns: cover full height left, title + controls
    /// right; lyrics / Up Next panels occupy the right column.
    private func landscapeContent(geo: GeometryProxy) -> some View {
        let pad = EdgeInsets(
            top: geo.safeAreaInsets.top + 8,
            leading: geo.safeAreaInsets.leading + 28,
            bottom: geo.safeAreaInsets.bottom + 8,
            trailing: geo.safeAreaInsets.trailing + 28
        )
        let columnWidth = (geo.size.width - pad.leading - pad.trailing) * 0.44
        let columnHeight = geo.size.height - pad.top - pad.bottom - 44
        return VStack(spacing: 0) {
            topBar
            HStack(alignment: .center, spacing: 24) {
                panelOrCover(maxWidth: columnWidth, maxHeight: columnHeight)
                VStack(alignment: .leading, spacing: 0) {
                    Spacer(minLength: 0)
                    titleRow
                    SeekBar(player: player)
                        .padding(.top, 14)
                    statusRow
                        .padding(.top, 6)
                    transportRow
                    VolumeBar()
                    bottomBar
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.top, 12)
        }
        .padding(pad)
    }

    // MARK: - Cover / panels

    /// The cover, or the lyrics / Up Next panel in its place.
    /// The cover is the page's only cover view: it moves between
    /// full size and 64pt beside the title with
    /// `matchedGeometryEffect`.
    @ViewBuilder
    private func panelOrCover(maxWidth: CGFloat, maxHeight: CGFloat) -> some View {
        switch panel {
        case .none:
            coverImage(cornerRadius: 12, isSource: true)
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: maxWidth, maxHeight: maxHeight)
                .shadow(color: .black.opacity(0.35), radius: 16, y: 14)
        case .lyrics:
            if let store = player.lyricsStore, player.currentTrack != nil {
                LyricsPanelView(store: store, player: player, fontSize: 28)
                    .frame(maxWidth: maxWidth, maxHeight: maxHeight)
            } else {
                noLyricsEmptyState
                    .frame(maxWidth: maxWidth, maxHeight: maxHeight)
            }
        case .upNext:
            UpNextPanelView(player: player)
                .frame(maxWidth: maxWidth, maxHeight: maxHeight)
        }
    }

    private var noLyricsEmptyState: some View {
        Text(L.string("lyrics.none"))
            .font(.subheadline)
            .foregroundStyle(.white.opacity(0.6))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The cover poster. Pauses shrink it to 0.84x on a spring.
    @ViewBuilder
    private func coverImage(cornerRadius: CGFloat, isSource: Bool) -> some View {
        ZStack {
            if let cover = player.currentTrack?.coverURL {
                AsyncImage(url: cover) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.secondary.opacity(0.2)
                }
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            } else {
                Image(systemName: "music.note")
                    .font(.largeTitle)
                    .foregroundStyle(.white.opacity(0.7))
                    .background(Color.secondary.opacity(0.2))
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            }
        }
        .matchedGeometryEffect(id: "cover", in: coverNamespace, properties: .frame, isSource: isSource)
        .scaleEffect(player.isPlaying ? 1 : 0.84)
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: player.isPlaying)
    }

    // MARK: - Background

    /// Blurred cover, slowly breathing, under an average-cover
    /// colour gradient (black mix 0.2 top → 0.62 bottom). Falls
    /// back to a dark neutral gradient with no cover.
    private var standardBackground: some View {
        ZStack {
            if let cover = player.currentTrack?.coverURL {
                AsyncImage(url: cover) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color(.systemGray6)
                }
                .blur(radius: 60)
                .scaleEffect(breathing ? 1.46 : 1.4)
            } else {
                Color(.systemGray6)
            }
            LinearGradient(
                colors: [
                    averageColor.color.darkened(by: 0.2),
                    averageColor.color.darkened(by: 0.62),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
    }

    // MARK: - Top bar

    /// Chevron-down close (40pt circle, white 0.14) top-left;
    /// grabber capsule (36x5, white 0.35) centred at the top.
    private var topBar: some View {
        ZStack {
            Capsule()
                .fill(.white.opacity(0.35))
                .frame(width: 36, height: 5)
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
            }
        }
    }

    // MARK: - Title row

    /// Title .title3 bold + artist .title3 grey, both single
    /// line; the cover sits at 64pt beside them while a panel is
    /// open. Heart (22–24pt) + "..." menu (40pt circle, white
    /// 0.16) on the right.
    private var titleRow: some View {
        HStack(spacing: 12) {
            if panel != .none {
                coverImage(cornerRadius: 8, isSource: false)
                    .frame(width: 64, height: 64)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(player.currentTrack?.title ?? "")
                    .font(.title3.bold())
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(player.currentTrack?.artist ?? L.string("player.unknownArtist"))
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
            }
            Spacer()
            Button {
                player.toggleLikeCurrentTrack()
            } label: {
                Image(systemName: player.isCurrentTrackLiked ? "heart.fill" : "heart")
                    .font(.system(size: 23))
                    .foregroundStyle(player.isCurrentTrackLiked ? .red : .white)
            }
            .disabled(player.currentTrack == nil)
            .accessibilityLabel(L.string(player.isCurrentTrackLiked ? "favorites.unlike" : "favorites.like"))
            Menu {
                moreMenuContent
            } label: {
                Image(systemName: "ellipsis")
                    .font(.title3)
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(.white.opacity(0.16), in: Circle())
            }
            .accessibilityLabel(L.string("player.more"))
        }
    }

    /// The "..." menu: like, song info, add to playlist, view
    /// artist / album, play MV, choose lyrics, lyric timing
    /// (synced lyrics only), simplified/traditional (Chinese
    /// lyrics only), open in video player, download, repeat
    /// picker, style picker, sleep timer, stop (red).
    @ViewBuilder
    private var moreMenuContent: some View {
        if let track = player.currentTrack {
            Button {
                player.toggleLikeCurrentTrack()
            } label: {
                Label(
                    L.string(player.isCurrentTrackLiked ? "favorites.unlike" : "favorites.like"),
                    systemImage: player.isCurrentTrackLiked ? "heart.fill" : "heart")
            }
            Button {
                showingSongInfo = true
            } label: {
                Label(L.string("nowplaying.menu.songInfo"), systemImage: "info.circle")
            }
            if let addToPlaylist = player.onAddToPlaylist {
                Button {
                    addToPlaylist(track)
                } label: {
                    Label(L.string("nowplaying.menu.addToPlaylist"), systemImage: "plus")
                }
            }
            if let viewArtist = player.onViewArtist {
                Button {
                    viewArtist(track)
                } label: {
                    Label(L.string("nowplaying.menu.viewArtist"), systemImage: "person")
                }
            }
            if let viewAlbum = player.onViewAlbum {
                Button {
                    viewAlbum(track)
                } label: {
                    Label(L.string("nowplaying.menu.viewAlbum"), systemImage: "square.stack")
                }
            }
            if player.showsMVAction {
                Button {
                    player.openMusicVideo()
                } label: {
                    Label(L.string("nowplaying.playMV"), systemImage: "music.note.tv")
                }
                .disabled(player.isResolving)
            }
            if player.lyricsStore != nil {
                Button {
                    showingLyricsEditor = true
                } label: {
                    Label(L.string("nowplaying.chooseLyrics"), systemImage: "text.quote")
                }
                if player.lyricsStore?.hasSyncedLyrics == true {
                    Button {
                        showingLyricsTiming = true
                    } label: {
                        Label(L.string("nowplaying.lyricsTime"), systemImage: "timer")
                    }
                }
                if player.lyricsStore?.lyricsContainChinese == true {
                    Button {
                        player.lyricsStore?.useSimplifiedChinese.toggle()
                    } label: {
                        Label(L.string("nowplaying.convertScript"), systemImage: "character.book.closed")
                    }
                }
            }
            if player.showsVideoAction {
                Button {
                    player.openVideoPlayer()
                } label: {
                    Label(L.string("nowplaying.menu.openInVideoPlayer"), systemImage: "play.rectangle")
                }
                .disabled(player.isResolving)
            }
            Button {
                Task { await player.download(track: track) }
            } label: {
                Label(L.string("nowplaying.menu.download"), systemImage: "arrow.down.circle")
            }
            .disabled(player.isDownloading)
            Picker(L.string("nowplaying.menu.repeat"), selection: Binding(
                get: { player.queue?.repeatMode ?? .off },
                set: { player.setRepeatMode($0) }
            )) {
                Text(L.string("nowplaying.repeat.off")).tag(RepeatMode.off)
                Text(L.string("nowplaying.repeat.all")).tag(RepeatMode.all)
                Text(L.string("nowplaying.repeat.one")).tag(RepeatMode.one)
            }
            Picker(L.string("nowplaying.menu.playerStyle"), selection: Binding(
                get: { player.presentedStyle },
                set: { player.setPlayerStyle($0) }
            )) {
                ForEach(PlayerStyle.allCases, id: \.self) { style in
                    Text(playerStyleName(style)).tag(style)
                }
            }
            Menu(L.string("nowplaying.menu.sleepTimer")) {
                Button(L.string("nowplaying.sleep.15")) { player.setSleepTimer(minutes: 15) }
                Button(L.string("nowplaying.sleep.30")) { player.setSleepTimer(minutes: 30) }
                Button(L.string("nowplaying.sleep.60")) { player.setSleepTimer(minutes: 60) }
                Button(L.string("nowplaying.sleep.off")) { player.setSleepTimer(minutes: nil) }
            }
            Button(role: .destructive) {
                player.stop()
            } label: {
                Label(L.string("player.stop"), systemImage: "xmark")
            }
        }
    }

    private func playerStyleName(_ style: PlayerStyle) -> String {
        switch style {
        case .standard: return L.string("settings.playerStyle.standard")
        case .glass: return L.string("settings.playerStyle.glass")
        case .studio: return L.string("settings.playerStyle.studio")
        case .turntable: return L.string("settings.playerStyle.turntable")
        }
    }

    // MARK: - Status row

    /// Fixed 26pt: failure text (amber) / "finding the best
    /// channel…" / sleep timer badge; repeat button on the right
    /// (Off = two hand-drawn right arrows, All / One = system
    /// symbols), tapping cycles Off → All → One.
    private var statusRow: some View {
        HStack {
            statusText
            Spacer()
            Button {
                player.cycleRepeatMode()
            } label: {
                repeatButtonLabel
            }
            .accessibilityLabel(L.string("nowplaying.menu.repeat"))
        }
        .frame(height: 26)
    }

    @ViewBuilder
    private var statusText: some View {
        if let errorKey = player.errorKey {
            Text(L.string(errorKey))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.orange)
                .lineLimit(1)
        } else if player.isResolving {
            Text(L.string("nowplaying.resolving"))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
        } else if let remaining = player.sleepTimerRemaining {
            Label(formatSleep(remaining), systemImage: "moon.zzz.fill")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(.white.opacity(0.16), in: Capsule())
                .monospacedDigit()
        } else {
            Text("")
        }
    }

    @ViewBuilder
    private var repeatButtonLabel: some View {
        switch player.queue?.repeatMode ?? .off {
        case .off:
            RepeatOffIcon()
                .foregroundStyle(.white.opacity(0.7))
        case .all:
            Image(systemName: "repeat")
                .foregroundStyle(Color.accentColor)
        case .one:
            Image(systemName: "repeat.1")
                .foregroundStyle(Color.accentColor)
        }
    }

    private func formatSleep(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    // MARK: - Transport row

    /// 84pt: previous 30pt / play-pause 44pt in a 72pt frame /
    /// next 30pt. On failure the middle becomes retry; while
    /// resolving it becomes a large spinner.
    private var transportRow: some View {
        HStack {
            Button {
                player.previousTrack()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.white)
            }
            .disabled(player.currentTrack == nil)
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
                        .font(.system(size: 40))
                        .foregroundStyle(.white)
                } else if player.isResolving {
                    ProgressView()
                        .scaleEffect(1.6)
                        .tint(.white)
                } else {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: 72, height: 72)
            .disabled(player.currentTrack == nil)
            Spacer()
            Button {
                player.nextTrack()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.white)
            }
            .disabled(player.currentTrack == nil)
        }
        .frame(height: 84)
    }

    // MARK: - Bottom bar

    /// 50pt, three equal parts: lyrics / AirPlay / Up Next.
    /// Selected: white 0.9 circle + coloured icon.
    private var bottomBar: some View {
        HStack(spacing: 0) {
            bottomBarButton(
                systemName: "quote.bubble",
                isSelected: panel == .lyrics,
                label: L.string("lyrics.title")
            ) {
                if panel == .lyrics {
                    panel = .none
                } else {
                    panel = .lyrics
                }
            }
            AirPlayButton()
                .frame(width: 40, height: 40)
                .frame(maxWidth: .infinity)
                .accessibilityLabel(L.string("nowplaying.airPlay"))
            bottomBarButton(
                systemName: "list.bullet",
                isSelected: panel == .upNext,
                label: L.string("nowplaying.upNext")
            ) {
                if panel == .upNext {
                    panel = .none
                } else {
                    panel = .upNext
                }
            }
        }
        .frame(height: 50)
    }

    private func bottomBarButton(systemName: String, isSelected: Bool, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                if isSelected {
                    Circle()
                        .fill(.white.opacity(0.9))
                        .frame(width: 40, height: 40)
                }
                Image(systemName: systemName)
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : .white.opacity(0.6))
            }
            .frame(maxWidth: .infinity)
        }
        .accessibilityLabel(label)
    }

    // MARK: - Refusal toast

    /// Top toast (lock icon + purple rounded background) when a
    /// Pro style's free tries ran out: "Glass and Studio styles
    /// are for Pro members only." + "Your %@ free tries are used
    /// up." Clears itself after 3.5 s (see PlayerViewModel).
    @ViewBuilder
    private var refusalToast: some View {
        if let style = player.skinRefusalStyle {
            HStack(spacing: 10) {
                Image(systemName: "lock.fill")
                    .foregroundStyle(.white)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L.string("skin.refusal.title"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Text(String(format: L.string("skin.refusal.usedUp"), playerStyleName(style)))
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.85))
                }
                Spacer()
            }
            .padding(12)
            .background(Color.purple, in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, 20)
            .padding(.top, 12)
        }
    }
}

// MARK: - Repeat Off icon

/// Two small hand-drawn right arrows (Yingxia's repeat-off
/// glyph): two ">" strokes drawn with paths, not a system
/// symbol.
struct RepeatOffIcon: View {
    var body: some View {
        HStack(spacing: 2) {
            chevron
            chevron
        }
    }

    private var chevron: some View {
        Path { path in
            path.move(to: CGPoint(x: 1, y: 1))
            path.addLine(to: CGPoint(x: 6, y: 6))
            path.addLine(to: CGPoint(x: 1, y: 11))
        }
        .stroke(.white.opacity(0.7), lineWidth: 2)
        .frame(width: 7, height: 12)
    }
}

// MARK: - AirPlay

/// The system route picker (white 0.6 when idle).
struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.activeTintColor = .white
        picker.tintColor = UIColor.white.withAlphaComponent(0.6)
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

// MARK: - Volume

/// Bridge to the hidden MPVolumeView's slider: the visible
/// custom bar drives the real system volume through it.
final class VolumeBridge: ObservableObject {
    weak var systemSlider: UISlider?
    @Published var volume: Float = AVAudioSession.sharedInstance().outputVolume

    func setVolume(_ value: Float) {
        volume = min(1, max(0, value))
        guard let slider = systemSlider else { return }
        slider.setValue(volume, animated: false)
        slider.sendActions(for: .valueChanged)
    }
}

/// A 1x1 MPVolumeView, hidden: its internal slider is what
/// really changes the system volume.
struct HiddenVolumeView: UIViewRepresentable {
    let bridge: VolumeBridge

    func makeUIView(context: Context) -> VolumeHostView {
        VolumeHostView(bridge: bridge)
    }

    func updateUIView(_ uiView: VolumeHostView, context: Context) {}

    final class VolumeHostView: UIView {
        let bridge: VolumeBridge
        private let volumeView = MPVolumeView()

        init(bridge: VolumeBridge) {
            self.bridge = bridge
            super.init(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
            volumeView.showsRouteButton = false
            volumeView.frame = bounds
            addSubview(volumeView)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layoutSubviews() {
            super.layoutSubviews()
            if bridge.systemSlider == nil {
                bridge.systemSlider = volumeView.subviews.compactMap { $0 as? UISlider }.first
            }
        }
    }
}

/// Volume row, 40pt: speaker.fill + thin bar (7pt, 12pt while
/// dragging) + speaker.wave.3.fill. Dragging sets the volume
/// through the hidden MPVolumeView; tapping jumps to the point.
struct VolumeBar: View {
    @StateObject private var bridge = VolumeBridge()
    @State private var dragging: Double?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
                .foregroundStyle(.white.opacity(0.8))
            GeometryReader { proxy in
                let fraction = dragging ?? Double(bridge.volume)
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
                        guard width > 0 else { return }
                        let fraction = min(1, max(0, Double(value.location.x / width)))
                        dragging = fraction
                        bridge.setVolume(Float(fraction))
                    }
                    .onEnded { _ in dragging = nil })
                .animation(.easeOut(duration: 0.15), value: dragging == nil)
            }
            .frame(height: 22)
            Image(systemName: "speaker.wave.3.fill")
                .foregroundStyle(.white.opacity(0.8))
            HiddenVolumeView(bridge: bridge)
                .frame(width: 1, height: 1)
                .opacity(0)
        }
        .frame(height: 40)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L.string("player.volume"))
        .accessibilityValue("\(Int(bridge.volume * 100))%")
        .accessibilityAdjustableAction { direction in
            bridge.setVolume(bridge.volume + (direction == .increment ? 0.1 : -0.1))
        }
    }
}

// MARK: - Seek bar

/// Drag-from-origin seek bar, after Yingxia's MusicScrubber
/// (design studied, code written fresh): a drag moves from where
/// the song is by the finger's travel — a touch away from the
/// thumb does not jump there; only a tap goes to its point. The
/// fill is a rectangle clipped to the track's capsule, not a
/// capsule of its own: a capsule narrower than the bar's height
/// draws as a lens, so the fill's left end would come out
/// pointed. Elapsed on the left, -remaining on the right;
/// VoiceOver adjusts ±10 s.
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
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.7))
                    .monospacedDigit()
                Spacer()
                Text(total > 0 ? "-" + formatTime(total - position) : "--:--")
                    .font(.caption2.weight(.semibold))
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

// MARK: - Up Next panel

/// The queue ahead, in play order: title "待播清单" + remaining
/// count + shuffle / repeat capsule toggles; each row is a 44pt
/// cover + title / artist + duration. Long-press removes a track
/// from the queue. Empty state: "没有待播歌曲".
struct UpNextPanelView: View {
    @ObservedObject var player: PlayerViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(L.string("nowplaying.upNext"))
                    .font(.headline)
                    .foregroundStyle(.white)
                Text(String(format: L.string("nowplaying.upNext.remaining"), player.upNextTracks.count))
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.6))
                Spacer()
                capsuleToggle(
                    label: L.string("nowplaying.shuffle"),
                    systemName: "shuffle",
                    isOn: player.queue?.isShuffling == true
                ) {
                    player.toggleShuffle()
                }
                capsuleToggle(
                    label: repeatLabel,
                    systemName: repeatIcon,
                    isOn: player.queue?.repeatMode != .off
                ) {
                    player.cycleRepeatMode()
                }
            }
            .padding(.bottom, 10)
            if player.upNextTracks.isEmpty {
                Text(L.string("nowplaying.upNext.empty"))
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(player.upNextTracks, id: \.index) { entry in
                            upNextRow(entry.track, index: entry.index)
                        }
                    }
                }
            }
        }
    }

    private var repeatIcon: String {
        switch player.queue?.repeatMode ?? .off {
        case .off: return "repeat"
        case .all: return "repeat"
        case .one: return "repeat.1"
        }
    }

    private var repeatLabel: String {
        switch player.queue?.repeatMode ?? .off {
        case .off: return L.string("nowplaying.repeat.off")
        case .all: return L.string("nowplaying.repeat.all")
        case .one: return L.string("nowplaying.repeat.one")
        }
    }

    private func capsuleToggle(label: String, systemName: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: systemName)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(isOn ? .white.opacity(0.9) : .white.opacity(0.16), in: Capsule())
                .foregroundStyle(isOn ? .black : .white)
        }
    }

    private func upNextRow(_ track: PlaylistTrack, index: Int) -> some View {
        Button {
            player.playTrack(at: index)
        } label: {
            HStack(spacing: 10) {
                if let cover = track.coverURL {
                    AsyncImage(url: cover) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.secondary.opacity(0.2)
                    }
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    Image(systemName: "music.note")
                        .frame(width: 44, height: 44)
                        .background(Color.secondary.opacity(0.2), in: RoundedRectangle(cornerRadius: 8))
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.title)
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if let artist = track.artist {
                        Text(artist)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.5))
                            .lineLimit(1)
                    }
                }
                Spacer()
                if let duration = track.durationSeconds {
                    Text(formatTime(duration))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.5))
                        .monospacedDigit()
                }
            }
            .padding(.vertical, 6)
        }
        .contextMenu {
            Button(role: .destructive) {
                player.removeFromQueue(trackIndex: index)
            } label: {
                Label(L.string("nowplaying.upNext.remove"), systemImage: "trash")
            }
        }
    }
}

// MARK: - Song info sheet

/// The "歌曲信息" sheet from the "..." menu: title / artist /
/// album / duration / source / audio quality, read-only.
struct SongInfoSheet: View {
    @ObservedObject var player: PlayerViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let track = player.currentTrack {
                    infoRow(L.string("nowplaying.info.title"), value: track.title)
                    if let artist = track.artist {
                        infoRow(L.string("nowplaying.info.artist"), value: artist)
                    }
                    if let album = track.album {
                        infoRow(L.string("nowplaying.info.album"), value: album)
                    }
                    if let duration = track.durationSeconds {
                        infoRow(L.string("nowplaying.info.duration"), value: formatTime(duration))
                    }
                    infoRow(L.string("nowplaying.info.source"), value: sourceCredit)
                    if let quality = player.audioSourceLabel {
                        infoRow(L.string("nowplaying.info.quality"), value: quality)
                    }
                }
            }
            .navigationTitle(L.string("nowplaying.menu.songInfo"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L.string("lyrics.cancel")) { dismiss() }
                }
            }
        }
    }

    private func infoRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .multilineTextAlignment(.trailing)
        }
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
}

// MARK: - Cover average colour

/// The cover's average colour (1x1 draw), for the standard
/// background gradient. Falls back to dark grey with no cover.
@MainActor
final class CoverAverageColor: ObservableObject {
    @Published var color: Color = Color(white: 0.12)
    private var task: Task<Void, Never>?

    func load(url: URL?) {
        task?.cancel()
        guard let url else {
            color = Color(white: 0.12)
            return
        }
        task = Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = UIImage(data: data),
                  let cgImage = image.cgImage else { return }
            let uiColor = CoverAverageColor.averageColor(of: cgImage)
            guard !Task.isCancelled else { return }
            color = Color(uiColor)
        }
    }

    private static func averageColor(of cgImage: CGImage) -> UIColor {
        let width = 1
        let height = 1
        let bytesPerPixel = 4
        let bytesPerRow = bytesPerPixel * width
        var pixel = [UInt8](repeating: 0, count: bytesPerPixel)
        guard let context = CGContext(
            data: &pixel,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return UIColor(white: 0.12, alpha: 1) }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return UIColor(
            red: CGFloat(pixel[0]) / 255,
            green: CGFloat(pixel[1]) / 255,
            blue: CGFloat(pixel[2]) / 255,
            alpha: 1
        )
    }
}

extension Color {
    /// Mix this colour toward black by `amount` (0 = unchanged,
    /// 1 = black): the standard background gradient.
    func darkened(by amount: CGFloat) -> Color {
        let uiColor = UIColor(self)
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        guard uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return self }
        let factor = 1 - min(1, max(0, amount))
        return Color(red: Double(red * factor), green: Double(green * factor), blue: Double(blue * factor))
    }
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
