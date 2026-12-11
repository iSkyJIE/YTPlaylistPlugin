import Foundation
import XCTest
@testable import AlohaCore
import AlohaSoundC

// Sound engine (1.0.106): Yingxia `MusicSoundTests`
// (`Tests/TVCoreTests/MusicSoundTests.swift`, HEAD 1e1ac37), the
// parts that run on Linux — the filter design against the C
// kernel's own response, settings persistence, levelling gains,
// the loudness store, and the crossfade rules. Yingxia's
// processor/meter rig tests drive `MusicSoundProcessor` /
// `MusicLoudnessMeter` through AVFoundation buffer lists; those
// types live in the plugin layer here, so that half is not
// covered locally and is stated as unverified in the report.

final class MusicSoundTests: XCTestCase {

    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    private func settings(_ bands: [Double], preamp: Double = 0) -> MusicSoundSettings {
        var settings = MusicSoundSettings()
        settings.equalizer = true
        settings.curve = MusicEqualizerCurve(bands: bands, preamp: preamp)
        settings.preset = nil
        return settings
    }

    /// Yingxia `designHitsTheSliders`: the designed filters put
    /// every band centre on its slider, at three rates.
    func testDesignHitsTheSliders() {
        var generator = SeededGenerator(state: 7)
        let cases = MusicSoundPreset.presets.map(\.curve.bands)
            + (0..<20).map { _ in (0..<10).map { _ in Double.random(in: -12...12, using: &generator) } }
            + [Array(repeating: 12.0, count: 10), Array(repeating: -12.0, count: 10),
               [12, -12, 12, -12, 12, -12, 12, -12, 12, -12]]
        for rate in [44_100.0, 48_000, 96_000] {
            for sliders in cases {
                let gains = MusicEqualizerDesign.filterGains(for: sliders, rate: rate)
                for band in 0..<10 {
                    let response = (0..<10).reduce(0.0) {
                        $0 + yx_sound_band_response_db(Int32($1), gains[$1], MusicEqualizerDesign.q, rate,
                                                       MusicEqualizerDesign.frequencies[band])
                    }
                    XCTAssertLessThan(abs(response - sliders[band]), 0.05,
                                      "rate \(rate) band \(band): \(response) for \(sliders[band])")
                }
            }
        }
    }

    /// Yingxia `headroom`: automatic headroom takes the highest
    /// boost off the input; off, nothing is limited or active.
    func testHeadroom() {
        var sound = settings([6, 5.5, 4.5, 2.5, 1, 0, 0, 0, 0, 0])
        let params = MusicEqualizerDesign.parameters(sound, rate: 48_000)
        XCTAssertTrue(params.gain_db < -5.9 && params.gain_db > -7)
        XCTAssertEqual(params.limit, 1)
        XCTAssertEqual(params.active, 1)
        sound.equalizer = false
        let off = MusicEqualizerDesign.parameters(sound, rate: 48_000)
        XCTAssertEqual(off.gain_db, 0)
        XCTAssertEqual(off.limit, 0)
        XCTAssertEqual(off.active, 0)
    }

    /// Yingxia `defaultsAndPersistence`: off by default, saved
    /// settings come back clamped, a partial entry keeps defaults.
    func testDefaultsAndPersistence() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "sound-\(UUID().uuidString)"))
        let loaded = MusicSoundSettings.load(defaults)
        XCTAssertFalse(loaded.processes)
        XCTAssertFalse(loaded.equalizer)
        XCTAssertFalse(loaded.levelling)
        XCTAssertFalse(loaded.crossfade)
        var changed = loaded
        changed.equalizer = true
        changed.curve = MusicEqualizerCurve(bands: [20, -20, 1], preamp: 3)
        changed.crossfadeSeconds = 30
        changed.save(defaults)
        let again = MusicSoundSettings.load(defaults)
        XCTAssertEqual(again.curve.bands, [12, -12, 1, 0, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(again.crossfadeSeconds, 12)
        defaults.set(Data(#"{"levelling":true}"#.utf8), forKey: MusicSoundSettings.key)
        let partial = MusicSoundSettings.load(defaults)
        XCTAssertTrue(partial.levelling)
        XCTAssertEqual(partial.width, 1)
        XCTAssertFalse(partial.equalizer)
    }

    /// Yingxia `customPresets`: the listener's presets are kept,
    /// at most 30; the app's are fourteen.
    func testCustomPresets() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "presets-\(UUID().uuidString)"))
        let many = (0..<40).map { MusicSoundPreset(id: "custom.\($0)", name: "Mine \($0)", curve: .flat) }
        MusicSoundSettings.savePresets(many, defaults)
        XCTAssertEqual(MusicSoundSettings.loadPresets(defaults).count, 30)
        XCTAssertEqual(MusicSoundPreset.presets.count, 14)
    }

    /// Yingxia `levellingGain`: gains stay in range and under
    /// the peak; ReplayGain tags parse.
    func testLevellingGain() {
        XCTAssertEqual(MusicLevelling.gain(for: MusicLoudnessMeasure(lufs: -8, peak: 1, seconds: 200)), -6)
        XCTAssertEqual(MusicLevelling.gain(for: MusicLoudnessMeasure(lufs: -40, peak: 0.1, seconds: 200)), 6)
        let raised = MusicLevelling.gain(for: MusicLoudnessMeasure(lufs: -20, peak: 0.8, seconds: 200))
        XCTAssertTrue(raised > 0 && 0.8 * pow(10, raised / 20) <= MusicEqualizerDesign.ceiling + 1e-9)
        XCTAssertEqual(MusicLevelling.decibels("-6.54 dB"), -6.54)
        XCTAssertEqual(MusicLevelling.decibels("+2.1dB"), 2.1)
        let tags = MusicLevelling.replayGain(in: [("REPLAYGAIN_TRACK_GAIN", "-7.00 dB"),
                                                   ("replaygain_track_peak", "0.98")])
        XCTAssertEqual(tags?.gain, -7)
        XCTAssertEqual(tags?.peak, 0.98)
        XCTAssertEqual(MusicLevelling.gain(replayGain: -7, peak: 0.98), -3)
    }

    /// Yingxia `store`: measures are kept by song and give a
    /// typical gain.
    func testLoudnessStore() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("loudness-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = MusicLoudnessStore(database: LookupDatabase.open(url: url))
        XCTAssertNil(store.measure(for: "qq:1"))
        for (index, lufs) in [-8.0, -10, -12, -9].enumerated() {
            store.save(MusicLoudnessMeasure(lufs: lufs, peak: 1, seconds: 180), for: "qq:\(index)")
        }
        store.flush()
        XCTAssertEqual(store.measure(for: "qq:1")?.lufs, -10)
        // Gains -6, -5, -4 and -2 dB (to -14 LUFS): the median
        // is between the middle two.
        XCTAssertEqual(store.typicalGain(), -4.5)
    }

    private func track(_ id: String, album: String?, artist: String = "A") -> PlaylistTrack {
        PlaylistTrack(videoId: id, title: id, artist: artist, durationSeconds: 200,
                      source: .qq, album: album)
    }

    /// Yingxia `albumContinuity`: never inside an album played
    /// in order; between other songs.
    func testAlbumContinuity() {
        let a = track("1", album: "Live"), b = track("2", album: "Live"), c = track("3", album: "Other")
        let queue = PlaybackQueue(tracks: [a, b, c])
        XCTAssertTrue(MusicCrossfade.continuesAlbum(a, b, queue: queue, shuffled: false))
        XCTAssertFalse(MusicCrossfade.continuesAlbum(a, b, queue: queue, shuffled: true))
        XCTAssertFalse(MusicCrossfade.continuesAlbum(b, c, queue: queue, shuffled: false))
        XCTAssertFalse(MusicCrossfade.continuesAlbum(a, track("4", album: "Live", artist: "B"),
                                                      queue: queue, shuffled: false))
        XCTAssertFalse(MusicCrossfade.applies(current: a, next: b, queue: queue, shuffled: false,
                                              repeatOne: false, duration: 200, seconds: 6))
        XCTAssertTrue(MusicCrossfade.applies(current: b, next: c, queue: queue, shuffled: false,
                                             repeatOne: false, duration: 200, seconds: 6))
        XCTAssertFalse(MusicCrossfade.applies(current: b, next: c, queue: queue, shuffled: false,
                                              repeatOne: true, duration: 200, seconds: 6))
        XCTAssertFalse(MusicCrossfade.applies(current: b, next: c, queue: queue, shuffled: false,
                                              repeatOne: false, duration: 20, seconds: 6))
    }

    /// Yingxia `start`: the fade starts on time, or early once
    /// the song has gone quiet.
    func testCrossfadeStart() {
        XCTAssertNil(MusicCrossfade.start(duration: 200, seconds: 6, quietSince: nil, now: 190))
        XCTAssertEqual(MusicCrossfade.start(duration: 200, seconds: 6, quietSince: nil, now: 194.1), 194.1)
        XCTAssertNil(MusicCrossfade.start(duration: 200, seconds: 6, quietSince: 185, now: 186))
        XCTAssertEqual(MusicCrossfade.start(duration: 200, seconds: 6, quietSince: 185, now: 186.6), 186.6)
        XCTAssertNil(MusicCrossfade.start(duration: 200, seconds: 6, quietSince: 100, now: 150))
        let (out, inGain) = MusicCrossfade.gains(0.37)
        XCTAssertLessThan(abs(out * out + inGain * inGain - 1), 1e-12)
    }
}
