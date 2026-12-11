// MARK: - Volume levelling and crossfade rules (1.0.106)
//
// Yingxia `MusicLevelling.swift` (`Sources/TVCore/
// MusicLevelling.swift`, HEAD 1e1ac37): the loudness measure, the
// levelling gain, the ReplayGain tag reading, the kept measures
// (`MusicLoudnessStore`) and whether two songs cross-fade
// (`MusicCrossfade`). The two parts that touch AVFoundation —
// reading an asset's ReplayGain tags and measuring a whole file —
// live in the plugin (`MusicLevellingMedia.swift`), so this core
// file stays Linux-testable; the split is the only structural
// change. Track/queue types are Aloha's (`PlaylistTrack` /
// `PlaybackQueue`) where Yingxia's are `MusicTrack` /
// `MusicQueue`, noted at each use.

import Foundation

/// A song's loudness, measured (ITU-R BS.1770) over the whole song or what was heard of it.
public struct MusicLoudnessMeasure: Codable, Equatable, Sendable {
    /// Integrated loudness, LUFS.
    public var lufs: Double
    /// The highest sample, linear (1 = full scale).
    public var peak: Double
    /// Seconds measured.
    public var seconds: Double
    public init(lufs: Double, peak: Double, seconds: Double) { self.lufs = lufs; self.peak = peak; self.seconds = seconds }
}

/// Volume levelling: every song brought to one loudness, as ReplayGain and Sound Check do.
public enum MusicLevelling {
    /// The loudness songs are brought to, LUFS (the level of most streaming services' normalisation).
    public static let target = -14.0
    public static let range = -12.0...6.0
    /// Gain for a song whose loudness isn't known yet, until it has been heard a while.
    public static let unknownGain = -4.0
    /// How much must be heard before the running measure moves the gain.
    public static let warmUp = 8.0
    /// How slowly a first play's gain follows the running measure, seconds (time constant).
    public static let followTau = 3.0
    /// A song heard this far (share of its length) has its measure kept.
    public static let keepShare = 0.9

    /// The gain bringing `measure` to the target, kept in range and so its peak stays under the ceiling.
    public static func gain(for measure: MusicLoudnessMeasure) -> Double {
        var gain = min(range.upperBound, max(range.lowerBound, target - measure.lufs))
        if gain > 0, measure.peak > 0 {
            let room = -20 * log10(measure.peak) + 20 * log10(MusicEqualizerDesign.ceiling)
            gain = min(gain, max(0, room))
        }
        return gain
    }

    /// The gain from a ReplayGain 2 track gain (whose reference is -18 LUFS), kept in range and under the peak.
    public static func gain(replayGain: Double, peak: Double?) -> Double {
        let lufs = -18 - replayGain
        return gain(for: MusicLoudnessMeasure(lufs: lufs, peak: peak ?? 0, seconds: 0))
    }

    /// "-6.54 dB" → -6.54.
    public static func decibels(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let number = trimmed.lowercased().hasSuffix("db") ? String(trimmed.dropLast(2)) : trimmed
        guard let value = Double(number.trimmingCharacters(in: .whitespaces)), value.isFinite, abs(value) < 60 else { return nil }
        return value
    }

    /// The ReplayGain track gain and peak in a file's metadata (FLAC/Vorbis comments, ID3 TXXX frames, MP4 freeform
    /// atoms all come through as items keyed by their names).
    public static func replayGain(in items: [(key: String, value: String)]) -> (gain: Double, peak: Double?)? {
        var gain: Double?, peak: Double?
        for item in items {
            let key = item.key.uppercased()
            if key.hasSuffix("REPLAYGAIN_TRACK_GAIN") { gain = decibels(item.value) }
            else if key.hasSuffix("REPLAYGAIN_TRACK_PEAK") { peak = Double(item.value.trimmingCharacters(in: .whitespaces)) }
        }
        return gain.map { ($0, peak) }
    }

}

/// Songs' measured loudness, by song, in the lookups database (Caches): a few numbers per song, the newest 5,000.
public final class MusicLoudnessStore: Sendable {
    public static let shared = MusicLoudnessStore(database: LookupDatabase.shared)
    static let limit = 5_000
    private let database: Database?

    init(database: Database?) { self.database = database }

    public func measure(for key: String) -> MusicLoudnessMeasure? {
        try? database?.read { db in
            try db.query("SELECT lufs, peak, seconds FROM music_loudness WHERE key = ?", [.text(key)]) { row in
                MusicLoudnessMeasure(lufs: row.double(0), peak: row.double(1), seconds: row.double(2))
            }.first
        }
    }

    public func save(_ measure: MusicLoudnessMeasure, for key: String, now: Date = Date()) {
        guard measure.lufs.isFinite, measure.peak.isFinite else { return }
        database?.writeLater { db in
            try db.execute("INSERT OR REPLACE INTO music_loudness(key, lufs, peak, seconds, saved) VALUES (?, ?, ?, ?, ?)",
                           [.text(key), .real(measure.lufs), .real(measure.peak), .real(measure.seconds), .real(now.timeIntervalSinceReferenceDate)])
            try LookupDatabase.cap("music_loudness", by: "saved", to: Self.limit, db)
        }
    }

    /// The median gain of the songs measured lately: where a song not heard before starts.
    public func typicalGain() -> Double? {
        let gains = (try? database?.read { db in
            try db.query("SELECT lufs, peak FROM music_loudness ORDER BY saved DESC LIMIT 200") { row in
                MusicLevelling.gain(for: MusicLoudnessMeasure(lufs: row.double(0), peak: row.double(1), seconds: 0))
            }
        }) ?? []
        guard gains.count >= 3 else { return nil }
        let sorted = gains.sorted(), middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    /// Waits for the queued writes (tests).
    func flush() { _ = try? database?.read { _ in } }
}

/// Whether two songs cross-fade, and how.
public enum MusicCrossfade {
    /// Equal-power gains at `progress` (0...1) through the fade: the outgoing song's and the incoming one's.
    public static func gains(_ progress: Double) -> (out: Double, in: Double) {
        let p = min(1, max(0, progress))
        return (cos(.pi / 2 * p), sin(.pi / 2 * p))
    }

    /// Whether `next` continues `current` the way an album's tracks do: the same album, in its order. Such songs often
    /// run into each other (live albums, concept albums), and a fade would cut that.
    public static func continuesAlbum(_ current: PlaylistTrack, _ next: PlaylistTrack, queue: PlaybackQueue, shuffled: Bool) -> Bool {
        guard !shuffled else { return false }
        if queue.collection?.kind == .album { return true }
        if let a = current.albumIDs, let b = next.albumIDs, a.contains(where: { b[$0.key] == $0.value }) { return true }
        guard let first = normalized(current.album), !first.isEmpty, first == normalized(next.album) else { return false }
        // Aloha's track carries one artist string where Yingxia's
        // carries the artist list (`MusicTrack.artists`): the same
        // name on both, case aside, is the counterpart check.
        guard let artist = normalized(current.artist), !artist.isEmpty else { return false }
        return artist == normalized(next.artist)
    }

    private static func normalized(_ text: String?) -> String? {
        text?.trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// Whether the song playing should fade into `next`: songs from catalogs (not a source's chapters), not Repeat One,
    /// not the same album in order, and a song long enough for the fade.
    public static func applies(current: PlaylistTrack, next: PlaylistTrack, queue: PlaybackQueue, shuffled: Bool, repeatOne: Bool,
                               duration: Double?, seconds: Double) -> Bool {
        // Yingxia also refuses a source's chapters
        // (`current.source == nil`, the TVBox episode check);
        // Aloha has no episode tracks, so that guard has no
        // counterpart here.
        guard !repeatOne, current.videoId != next.videoId,
              let duration, duration > seconds * 3 + 10 else { return false }
        return !continuesAlbum(current, next, queue: queue, shuffled: shuffled)
    }

    /// The song's time the fade starts: `seconds` before the end, or once it has gone quiet in its last stretch.
    public static func start(duration: Double, seconds: Double, quietSince: Double?, now: Double) -> Double? {
        let planned = duration - seconds
        if now >= planned { return now }
        // Silence in the last part (a long fade-out, or nothing at all before the end): the music is over.
        if let quietSince, quietSince >= duration - seconds - quietWindow, now - quietSince >= quietWait { return now }
        return nil
    }

    /// How long before the planned fade silence counts, and how long it must last.
    public static let quietWindow = 20.0
    public static let quietWait = 1.5
    /// The next song's player is made this long before the fade, so it starts at once.
    public static let preroll = 6.0
}
