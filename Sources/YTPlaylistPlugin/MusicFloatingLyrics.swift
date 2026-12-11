import AVKit
import Combine
import CoreMedia
import CoreText
import SwiftUI
import UIKit

// MARK: - Floating lyrics (1.0.107)
//
// Yingxia `App/MusicFloatingLyrics.swift` (HEAD 1e1ac37), the iOS
// branch: Picture in Picture fed with still pictures of the lyric
// lines. The settings rows arrived in 1.0.102
// (`MusicFloatingLyricsSettings`, `LyricsLook.floating`); this is
// the subsystem they switch. The macOS panel branch and the
// `-qaPictureLyrics` simulator helpers are not ported (this plugin
// is iOS-only, and QA launch arguments have no host to pass them).
//
// Adaptations, stated: Yingxia reads its `Store` (music session +
// video state); here the player is `PlayerViewModel`, "a video is
// playing" is `videoPresented`, and the current line is picked
// exactly as the Now Playing info picks it
// (`PlayerViewModel.swift:4094-4095`). Lines go through
// `LyricsStore.displayText` so the script choice matches the
// lyrics panel (Yingxia's content builder uses the raw line; its
// conversion happens in its own display layer). Observation:
// Yingxia tracks one `@Observable` store; Aloha's player and
// `LyricsLook` are `@Observable` too, but `LyricsStore` is an
// `ObservableObject`, so a Combine sink on its `objectWillChange`
// re-runs the update when lyrics load or change — the frame
// comparison keeps redraws to actual line changes either way.
// `Diagnostics` is `MusicDiagnostics`, as elsewhere in the plugin.
// Started from `makeRootView` (the plugin has no app entry;
// Yingxia starts it in `TVBoxApp.swift:128`).

/// What floating lyrics show (#5169): the line being sung and, with
/// Two Lines on, the next; the song's title until the first line, or
/// when it has no timed lyrics. Nil while nothing should show:
/// switched off, no song, or a video playing. (Yingxia
/// `MusicFloatingLyricsContent`, `App/MusicFloatingLyrics.swift:13-34`.)
struct MusicFloatingLyricsContent: Equatable {
    var current: String
    var next: String?
    /// The index of the current line, for word timing (nil for the title).
    var index: Int?
    var playing: Bool

    @MainActor static func make(_ player: PlayerViewModel) -> MusicFloatingLyricsContent? {
        let look = LyricsLook.shared
        guard look.floating.enabled, !player.videoPresented, let track = player.currentTrack else { return nil }
        let title = [track.title, track.displayArtist ?? ""].filter { !$0.isEmpty }.joined(separator: " — ")
        let store = player.lyricsStore
        guard let lyrics = store?.lyrics, lyrics.synced else {
            return MusicFloatingLyricsContent(current: title, next: nil, index: nil, playing: player.isPlaying)
        }
        let currentLyric = lyrics.lineIndex(at: player.currentTime + (store?.timeOffset ?? 0))
        let shown = lyrics.preview(current: currentLyric, showsNext: look.floating.twoLines)
        let next = shown.next.map { store?.displayText(lyrics.lines[$0].text) ?? lyrics.lines[$0].text }
        guard let index = shown.current else {
            return MusicFloatingLyricsContent(current: currentLyric == nil ? title : "♪", next: next, index: nil, playing: player.isPlaying)
        }
        return MusicFloatingLyricsContent(current: store?.displayText(lyrics.lines[index].text) ?? lyrics.lines[index].text,
                                          next: next, index: index, playing: player.isPlaying)
    }
}

/// Floating lyrics on iPhone and iPad (#5169): Picture in Picture fed
/// with still pictures of the lyric lines, drawn into a small sample
/// buffer only when the line, the play state or the look changes, so
/// it costs next to nothing while a song plays in the background. It
/// may start when the app goes to the background while a song plays;
/// never while a video plays (that player has Picture in Picture of
/// its own), and it ends when the app comes back. (Yingxia
/// `MusicPictureLyrics`, `App/MusicFloatingLyrics.swift:228-472`.)
@MainActor final class MusicPictureLyrics: NSObject {
    static let shared = MusicPictureLyrics()
    /// Pixels: small, wide enough for a long line at a readable size in the smallest Picture in Picture window.
    private static let pixels = CGSize(width: 720, height: 270)
    private var player: PlayerViewModel?
    private let layer = AVSampleBufferDisplayLayer()
    private var host: UIView?
    private var controller: AVPictureInPictureController?
    private var drawn: Frame?
    private var lyricsCancellable: AnyCancellable?

    /// What a picture shows; a new one is drawn only when this changes.
    private struct Frame: Equatable {
        var content: MusicFloatingLyricsContent
        var title: String
        var appearance: MusicLyricsAppearance
    }

    func start(_ player: PlayerViewModel) {
        guard self.player == nil, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        self.player = player
        layer.videoGravity = .resizeAspect
        NotificationCenter.default.addObserver(self, selector: #selector(cameBack), name: UIApplication.didBecomeActiveNotification, object: nil)
        // `LyricsStore` is an `ObservableObject`: Observation does
        // not track its reads, so its changes arrive here instead.
        // The hop to a Task lets the published value land first
        // (`objectWillChange` fires before it changes).
        lyricsCancellable = player.lyricsStore?.objectWillChange.sink { [weak self] _ in
            Task { @MainActor [weak self] in self?.update() }
        }
        observe()
    }

    private func observe() {
        withObservationTracking { _ = frame } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.update(); self?.observe() }
        }
        update()
    }

    private var frame: Frame? {
        guard let player, let content = MusicFloatingLyricsContent.make(player) else { return nil }
        return Frame(content: content, title: player.currentTrack?.title ?? "", appearance: LyricsLook.shared.appearance)
    }

    private func update() {
        guard let frame else { tearDown(); return }
        setUp()
        guard frame != drawn else { return }
        let playingChanged = drawn?.content.playing != frame.content.playing
        drawn = frame
        if let sample = Self.sample(frame) {
            if layer.status == .failed { layer.flush() }
            layer.enqueue(sample)
        }
        controller?.canStartPictureInPictureAutomaticallyFromInline = frame.content.playing
        if playingChanged { controller?.invalidatePlaybackState() }
    }

    private func setUp() {
        guard controller == nil else { return }
        // The layer must be in a window for Picture in Picture to take it: a tiny, almost clear view at the screen's
        // corner that takes no touches.
        guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return }
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 4, height: 1.5))
        view.isUserInteractionEnabled = false
        view.alpha = 0.02
        view.accessibilityElementsHidden = true
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        window.addSubview(view)
        host = view
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer, playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        controller.requiresLinearPlayback = false
        self.controller = controller
        MusicDiagnostics.shared.record(.info, "music", "floating lyrics ready")
    }

    private func tearDown() {
        guard controller != nil || host != nil else { return }
        if controller?.isPictureInPictureActive == true { controller?.stopPictureInPicture() }
        controller = nil
        layer.flushAndRemoveImage()
        layer.removeFromSuperlayer()
        host?.removeFromSuperview()
        host = nil
        drawn = nil
    }

    /// Back in the app: the lyrics are on its own screens again.
    @objc private func cameBack() {
        if controller?.isPictureInPictureActive == true { controller?.stopPictureInPicture() }
    }

    // MARK: Drawing

    private static func sample(_ frame: Frame) -> CMSampleBuffer? {
        let width = Int(pixels.width), height = Int(pixels.height)
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferCGImageCompatibilityKey: true,
                          kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &buffer) == kCVReturnSuccess,
              let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        let drawn: Bool = {
            guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return false }
            draw(frame, in: context, size: pixels)
            return true
        }()
        CVPixelBufferUnlockBaseAddress(buffer, [])
        guard drawn else { return nil }
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format) == noErr,
              let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer, formatDescription: format,
                                                       sampleTiming: &timing, sampleBufferOut: &sample) == noErr, let sample else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(attachments) > 0 {
            let first = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(first, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }

    /// A dark card: the song's title small at the top, the line being sung large and the next line under it, centred.
    private static func draw(_ frame: Frame, in context: CGContext, size: CGSize) {
        let appearance = frame.appearance
        let face = LyricsFace(rawValue: appearance.font) ?? .standard
        let scale = CGFloat(min(appearance.scale, 1.3))
        context.setFillColor(CGColor(red: 0.06, green: 0.07, blue: 0.1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        func cg(_ color: MusicLyricsColor?, _ fallback: CGColor) -> CGColor {
            color.map { CGColor(srgbRed: $0.red, green: $0.green, blue: $0.blue, alpha: $0.alpha) } ?? fallback
        }
        let white = CGColor(gray: 1, alpha: 1)
        var lines: [(String, CTFont, CGColor)] = []
        if !frame.title.isEmpty, frame.content.index != nil {
            lines.append((frame.title, face.boldFont(size: 24), CGColor(gray: 1, alpha: 0.45)))
        }
        lines.append((frame.content.current, face.boldFont(size: 50 * scale), cg(appearance.highlightColor ?? appearance.sungColor, white)))
        if let next = frame.content.next, !next.isEmpty {
            lines.append((next, face.boldFont(size: 36 * scale), cg(appearance.upcomingColor, CGColor(gray: 1, alpha: 0.6))))
        }
        let shaped = lines.map { text, font, color -> CTLine in
            let string = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            ])
            let line = CTLineCreateWithAttributedString(string)
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            let room = Double(size.width - 48)
            guard width > room else { return line }
            let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            ]))
            return CTLineCreateTruncatedLine(line, room, .end, ellipsis) ?? line
        }
        let gap: CGFloat = 14 * CGFloat(appearance.lineSpacing)
        let heights = shaped.map { line -> (ascent: CGFloat, descent: CGFloat) in
            var ascent: CGFloat = 0, descent: CGFloat = 0
            _ = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            return (ascent, descent)
        }
        let total = heights.reduce(0) { $0 + $1.ascent + $1.descent } + gap * CGFloat(max(0, shaped.count - 1))
        var top = (size.height + total) / 2
        for (line, height) in zip(shaped, heights) {
            let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            context.textPosition = CGPoint(x: (size.width - width) / 2, y: top - height.ascent)
            CTLineDraw(line, context)
            top -= height.ascent + height.descent + gap
        }
    }
}

extension MusicPictureLyrics: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        MainActor.assumeIsolated {
            guard let player, player.isPlaying != playing else { return }
            player.togglePlayPause()
        }
    }

    /// A stream without a timeline: Picture in Picture shows play and pause, no scrubber.
    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        MainActor.assumeIsolated { !(player?.isPlaying ?? false) }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                skipByInterval skipInterval: CMTime,
                                                completion completionHandler: @escaping () -> Void) {
        MainActor.assumeIsolated {
            if let player { player.seek(to: player.currentTime + skipInterval.seconds) }
        }
        completionHandler()
    }
}

extension MusicPictureLyrics: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                failedToStartPictureInPictureWithError error: Error) {
        MainActor.assumeIsolated { MusicDiagnostics.shared.record(.info, "music", "floating lyrics didn't start: \(error.localizedDescription)") }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        completionHandler(true)
    }
}
