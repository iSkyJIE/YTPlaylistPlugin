// MARK: - Sound controller (1.0.106)
//
// Yingxia `MusicSoundController` (`App/MusicSoundController.swift`,
// HEAD 1e1ac37): the listener's sound settings and the songs they
// apply to — one tap per song playing, a setting change reaching
// every tap at once, levelling gains from kept measures /
// ReplayGain tags / the running meter, and the preset list.
// Adaptations, stated: no `-qaSound` launch argument (Yingxia's QA
// path has no Aloha counterpart), diagnostics go to
// `MusicDiagnostics`, titles read through `L.string`, and a song's
// measure is keyed by its videoId (Yingxia keys by track id and
// keeps none for a TVBox episode; Aloha has no episodes).

import AVFoundation
import Foundation
import Observation

/// Music › Sound: the listener's equalizer, effects, volume levelling and crossfade, and the songs they apply to
/// (Docs/music-audio-effects.md). Each song playing that needs it has one `MusicAudioTap`; changing a setting reaches
/// every one of them at once, and the kernel glides to it.
@MainActor @Observable final class MusicSoundController {
    static let shared = MusicSoundController()

    var settings = MusicSoundSettings.load() {
        didSet {
            guard settings != oldValue else { return }
            settings.save()
            push()
            // Levelling turned on mid-song: the song's measure or tags, if it has them, rather than waiting to hear it.
            if settings.levelling, !oldValue.levelling, let current, let item = current.item, let tap = tap(for: item) {
                Task { await self.prepareLevel(tap, item: item, url: current.url) }
            }
        }
    }
    private(set) var customPresets = MusicSoundSettings.loadPresets()
    /// The song playing is a stream the sound can't reach (HLS): Sound says so.
    private(set) var unreachable = false

    private struct Entry {
        weak var item: AVPlayerItem?
        let tap: MusicAudioTap
        /// The song's measure is kept under this (its videoId).
        var key: String?
        var duration: Double?
        /// The levelling gain comes from the whole song (a measure or tags), not from what was heard so far.
        var levelKnown = false
    }
    @ObservationIgnored private var entries: [ObjectIdentifier: Entry] = [:]

    private func prune() { entries = entries.filter { $0.value.item != nil } }

    func tap(for item: AVPlayerItem?) -> MusicAudioTap? {
        guard let item else { return nil }
        prune()
        return entries[ObjectIdentifier(item)]?.tap
    }

    /// The song playing, so a setting turned on mid-song reaches it.
    private struct Current {
        weak var item: AVPlayerItem?
        let track: PlaylistTrack
        let duration: Double?
        let url: URL
    }
    @ObservationIgnored private var current: Current?

    /// The player was given `item` (MusicPlaybackSession.setItem): the tap to put on it before it plays, when Sound
    /// changes anything. Nil otherwise: the song then plays untouched, with no tap at all.
    func playing(_ item: AVPlayerItem, track: PlaylistTrack, duration: Double?, url: URL) -> MusicAudioTap? {
        current = Current(item: item, track: track, duration: duration, url: url)
        unreachable = false
        guard settings.processes else { return nil }
        return makeTap(for: item, track: track, duration: duration)
    }

    /// Puts `tap` on `item` and sets its levelling gain; true when the tap runs (not on HLS).
    @discardableResult func install(_ tap: MusicAudioTap, on item: AVPlayerItem, url: URL) async -> Bool {
        let tapped = await tap.install(on: item)
        reached(item, tapped)
        if tapped { MusicDiagnostics.shared.record(.info, "music", "sound: on (\(settings.equalizer ? settings.preset ?? "custom" : "no equalizer")\(settings.effectsOn ? ", effects" : "")\(settings.levelling ? ", leveling" : "")\(settings.crossfade ? ", crossfade" : ""))") }
        if tapped { await prepareLevel(tap, item: item, url: url) }
        return tapped
    }

    /// The tap for a song about to play (processing from its first sample), or one already playing (`startsNeutral`: the
    /// processing glides in).
    func makeTap(for item: AVPlayerItem, track: PlaylistTrack?, duration: Double?, startsNeutral: Bool = false) -> MusicAudioTap? {
        prune()
        if let existing = entries[ObjectIdentifier(item)] { return existing.tap }
        guard let processor = MusicSoundProcessor(settings: settings, startsNeutral: startsNeutral) else { return nil }
        let tap = MusicAudioTap(processor: processor, measuresLoudness: settings.levelling)
        // Yingxia keeps no measure for a source's episode
        // (`track.source == nil ? track.id : nil`); Aloha has no
        // episode tracks, so every song's measure is kept under
        // its videoId.
        entries[ObjectIdentifier(item)] = Entry(item: item, tap: tap, key: track?.videoId, duration: duration)
        return tap
    }

    /// Whether the tap could be put on the song: not on HLS.
    func reached(_ item: AVPlayerItem, _ tapped: Bool) {
        if !tapped { MusicDiagnostics.shared.record(.info, "music", "sound: no audio track to tap (HLS?)") }
        if current?.item === item { unreachable = !tapped && settings.processes }
    }

    /// Sets the song's levelling gain before it plays: from its measure, its ReplayGain tags (a downloaded file, which is
    /// also measured whole once it starts), or where songs usually land until it has been heard a while.
    func prepareLevel(_ tap: MusicAudioTap, item: AVPlayerItem, url: URL) async {
        guard settings.levelling, let key = entries[ObjectIdentifier(item)]?.key else { return }
        let store = MusicLoudnessStore.shared
        let (measure, typical) = await Task.detached(priority: .userInitiated) { (store.measure(for: key), store.typicalGain()) }.value
        if let measure {
            tap.processor.setLevel(MusicLevelling.gain(for: measure))
            known(item)
            return
        }
        if url.isFileURL, let tags = await MusicLevelling.replayGain(of: item.asset) {
            tap.processor.setLevel(MusicLevelling.gain(replayGain: tags.gain, peak: tags.peak))
            known(item)
        } else {
            tap.processor.setLevel(typical ?? MusicLevelling.unknownGain)
        }
        guard url.isFileURL else { return }
        // A file is there whole: measured in well under a second, then exact from that moment and on every later play.
        Task { [weak self, weak item] in
            guard let measured = await MusicLevelling.measure(file: url) else { return }
            store.save(measured, for: key)
            guard let self, let item, let entry = self.entries[ObjectIdentifier(item)], !entry.levelKnown else { return }
            entry.tap.processor.setLevel(MusicLevelling.gain(for: measured), tau: 0.5)
            self.known(item)
            MusicDiagnostics.shared.record(.info, "music", String(format: "levelling: file measured %.1f LUFS", measured.lufs))
        }
    }

    private func known(_ item: AVPlayerItem) { entries[ObjectIdentifier(item)]?.levelKnown = true }

    /// While a song plays: a first play's levelling follows the loudness heard so far, slowly.
    func follow(_ item: AVPlayerItem?) {
        guard settings.levelling, let item, let entry = entries[ObjectIdentifier(item)], !entry.levelKnown,
              let meter = entry.tap.meter, meter.seconds >= MusicLevelling.warmUp, let measure = meter.measure else { return }
        let gain = MusicLevelling.gain(for: measure)
        if abs(gain - entry.tap.processor.level) > 0.25 { entry.tap.processor.setLevel(gain, tau: MusicLevelling.followTau) }
    }

    /// The song stopped (it ended, or another took its place): its measure is kept when nearly all of it was heard.
    func finish(_ item: AVPlayerItem?) {
        guard let item, let entry = entries.removeValue(forKey: ObjectIdentifier(item)) else { return }
        guard settings.levelling, !entry.levelKnown, let key = entry.key, let measure = entry.tap.meter?.measure,
              let duration = entry.duration, duration > 30, measure.seconds >= duration * MusicLevelling.keepShare else { return }
        MusicLoudnessStore.shared.save(measure, for: key)
        MusicDiagnostics.shared.record(.info, "music", String(format: "levelling: kept %.1f LUFS", measure.lufs))
    }

    /// The level meter (Studio's wave) reads `item` through its tap, putting one on if it has none.
    func listen(to item: AVPlayerItem, with listener: MusicAudioListener) {
        if let tap = tap(for: item) { tap.setListener(listener); return }
        let playing = current?.item === item ? current : nil
        guard let tap = makeTap(for: item, track: playing?.track, duration: playing?.duration, startsNeutral: true) else { return }
        tap.setListener(listener)
        Task { [weak self] in
            if let playing { await self?.install(tap, on: item, url: playing.url) } else { _ = await tap.install(on: item) }
        }
    }

    private func push() {
        prune()
        if !settings.processes { unreachable = false }
        for entry in entries.values {
            entry.tap.processor.update(settings)
            entry.tap.setMeasuresLoudness(settings.levelling)
        }
        // Turned on mid-song: the song playing gets its tap now, starting neutral and gliding to the settings. Turned
        // off, a tap stays on until the song ends (neutral), since taking it away would jump the sound by its delay.
        if settings.processes, let current, let item = current.item, entries[ObjectIdentifier(item)] == nil,
           let tap = makeTap(for: item, track: current.track, duration: current.duration, startsNeutral: true) {
            Task { await self.install(tap, on: item, url: current.url) }
        }
    }

    // MARK: - The equalizer

    func choose(_ preset: MusicSoundPreset) {
        var next = settings
        next.curve = preset.curve
        next.preset = preset.id
        next.equalizer = true
        settings = next
    }

    func setBand(_ band: Int, to value: Double) {
        guard settings.curve.bands.indices.contains(band) else { return }
        var bands = settings.curve.bands
        bands[band] = (value * 2).rounded() / 2
        guard bands != settings.curve.bands else { return }
        var next = settings
        next.curve = MusicEqualizerCurve(bands: bands, preamp: settings.curve.preamp)
        next.preset = nil
        settings = next
    }

    func setPreamp(_ value: Double) {
        let rounded = (value * 2).rounded() / 2
        guard rounded != settings.curve.preamp else { return }
        var next = settings
        next.curve = MusicEqualizerCurve(bands: settings.curve.bands, preamp: rounded)
        next.preset = nil
        settings = next
    }

    /// The preset the curve is, or nil when edited.
    var currentPreset: MusicSoundPreset? {
        guard let id = settings.preset else { return nil }
        return (MusicSoundPreset.presets + customPresets).first { $0.id == id }
    }

    var presetName: String { currentPreset.map(Self.title) ?? L.string("sound.custom") }

    @discardableResult func savePreset(named name: String) -> MusicSoundPreset? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, customPresets.count < MusicSoundPreset.customLimit else { return nil }
        let preset = MusicSoundPreset(id: "custom." + UUID().uuidString, name: String(trimmed.prefix(40)), curve: settings.curve)
        customPresets.append(preset)
        MusicSoundSettings.savePresets(customPresets)
        settings.preset = preset.id
        return preset
    }

    func renamePreset(_ id: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = customPresets.firstIndex(where: { $0.id == id }) else { return }
        customPresets[index].name = String(trimmed.prefix(40))
        MusicSoundSettings.savePresets(customPresets)
    }

    func deletePreset(_ id: String) {
        customPresets.removeAll { $0.id == id }
        MusicSoundSettings.savePresets(customPresets)
        if settings.preset == id { settings.preset = nil }
    }

    var canSavePreset: Bool { customPresets.count < MusicSoundPreset.customLimit }

    static func title(_ preset: MusicSoundPreset) -> String {
        if let name = preset.name { return name }
        switch preset.id {
        case "flat": return L.string("sound.preset.flat")
        case "bassBoost": return L.string("sound.preset.bassBoost")
        case "bassReducer": return L.string("sound.preset.bassReducer")
        case "trebleBoost": return L.string("sound.preset.trebleBoost")
        case "vocal": return L.string("sound.preset.vocal")
        case "rock": return L.string("sound.preset.rock")
        case "pop": return L.string("sound.preset.pop")
        case "classical": return L.string("sound.preset.classical")
        case "jazz": return L.string("sound.preset.jazz")
        case "electronic": return L.string("sound.preset.electronic")
        case "acoustic": return L.string("sound.preset.acoustic")
        case "loudness": return L.string("sound.preset.loudness")
        case "smallSpeakers": return L.string("sound.preset.smallSpeakers")
        case "lateNight": return L.string("sound.preset.lateNight")
        default: return preset.id
        }
    }

    /// "On · Rock", "Off": what Sound's row in Music Settings says.
    var summary: String {
        var parts: [String] = []
        if settings.equalizer { parts.append(presetName) }
        if settings.effectsOn { parts.append(L.string("sound.effects")) }
        if settings.levelling { parts.append(L.string("sound.levelling")) }
        if settings.crossfade { parts.append(L.string("sound.crossfade")) }
        return parts.isEmpty ? L.string("sound.off") : parts.joined(separator: " · ")
    }
}
