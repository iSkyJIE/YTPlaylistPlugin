import Foundation

// MARK: - Playback timeline reconciliation
//
// The track duration parsed from the playlist listing (and
// `videoDetails.lengthSeconds`) is the truth. The duration an
// AVPlayerItem reports for the same track is usually the same —
// except for the progressive itag-140 fallback, whose files often
// have an empty `stts` atom: AVPlayer then reports about twice the
// real duration and keeps "playing" silence in the second half
// (FreeTube iOS, CLAUDE.md §7; Spotube reports the same doubling
// for fragmented MP4 on AVPlayer). A 4:19 song then shows 8:37 and
// does not advance until the silent pad runs out.
//
// This pure function reconciles the two: the item duration is only
// trusted when it agrees with the known true duration within
// tolerance. When it disagrees, the display is clamped to the true
// duration and reaching it counts as the natural end, so auto-next
// fires on time instead of waiting out the silence. The item clock
// itself is real time (the song really does end at the true length;
// only the reported total is stretched), so the position is clamped,
// never rescaled — and seeking stays 1:1 with the item clock.

/// Display values derived from the raw item clock and the known
/// true duration of the track.
public struct ReconciledPlayback: Sendable, Equatable {
    /// Elapsed seconds to show (clamped to the display duration).
    public let displayTime: Double
    /// Total seconds to show.
    public let displayDuration: Double
    /// True when the real audio has ended (the item may keep running
    /// silence after this point) — the caller synthesizes the natural
    /// end-of-track here instead of waiting for the item.
    public let hasEnded: Bool

    public init(displayTime: Double, displayDuration: Double, hasEnded: Bool) {
        self.displayTime = displayTime
        self.displayDuration = displayDuration
        self.hasEnded = hasEnded
    }
}

/// Reconcile the AVPlayerItem clock against the trusted duration.
///
/// - Parameters:
///   - itemCurrentTime: `player.currentTime` (seconds, may be NaN
///     before the item loads).
///   - itemDuration: `player.currentItem?.duration.seconds` (nil
///     before the item loads, NaN/infinite while streaming).
///   - trustedDuration: the known true length of the track
///     (`videoDetails.lengthSeconds`, else the parsed listing
///     duration), or nil when unknown.
/// - Returns: the values the UI should show, and whether the track
///   has effectively ended.
public func reconciledPlayback(
    itemCurrentTime: Double,
    itemDuration: Double?,
    trustedDuration: Double?
) -> ReconciledPlayback {
    let time = itemCurrentTime.isFinite && itemCurrentTime >= 0 ? itemCurrentTime : 0

    guard let trusted = trustedDuration, trusted.isFinite, trusted > 0 else {
        // No trusted duration: report the item as-is.
        let duration = (itemDuration ?? 0).isFinite && (itemDuration ?? 0) > 0 ? itemDuration! : 0
        return ReconciledPlayback(displayTime: time, displayDuration: duration, hasEnded: false)
    }

    guard let item = itemDuration, item.isFinite, item > 0 else {
        // Item duration unknown yet: show the trusted total and clamp
        // the position into it; the end is still decided by the item.
        return ReconciledPlayback(
            displayTime: min(time, trusted), displayDuration: trusted, hasEnded: false)
    }

    let tolerance = max(2.0, 0.05 * trusted)
    if abs(item - trusted) <= tolerance {
        // Agrees (the HLS path, or a healthy progressive file):
        // report the item as-is; its own end notification fires.
        return ReconciledPlayback(displayTime: time, displayDuration: item, hasEnded: false)
    }
    if item > trusted {
        // Stretched item (empty-stts itag 140, ~2x): clamp the display
        // to the true length and treat reaching it as the natural end.
        return ReconciledPlayback(
            displayTime: min(time, trusted), displayDuration: trusted, hasEnded: time >= trusted)
    }
    // Item genuinely shorter than the trusted length: it really does
    // end early; report the item and let its end notification fire.
    return ReconciledPlayback(displayTime: time, displayDuration: item, hasEnded: false)
}
