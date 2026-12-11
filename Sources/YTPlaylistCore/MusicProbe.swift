import Foundation

// MARK: - Probe result (Yingxia `MusicProbeResult`, adapted)
//
// What probing a resolved stream established, and how. Yingxia
// (`Sources/TVCore/MusicModels.swift:103-177`, HEAD 1e1ac37):
// the codec and duration come from the file itself — never from
// what a provider claimed, a URL extension, or a Content-Type —
// and `completeness` says whether the audio is the whole
// recording, a preview of it, or unknown. The resolver's
// `playable()` and `better()` read only this, so a mislabelled
// lossy stream can no longer pass as lossless and a preview can
// no longer play as the song (1.0.103, audit Area 7 G2/G21).
//
// The types themselves already live in `MusicServers.swift`
// (ported with the own libraries, 65b207d): `MusicAudioFormat`,
// `MusicCompleteness` and `MusicProbeResult` there are the same
// Yingxia shapes, so they are NOT redeclared here. Yingxia's
// `MusicCodec` is Aloha's `MusicOwnCodec` (same cases), so the
// Yingxia name is an alias for it.

// Yingxia's `MusicCodec` (`MusicModels.swift:103-121`, HEAD
// 1e1ac37) is Aloha's `MusicOwnCodec` (`MusicOwnLibraries.swift:124`):
// same cases, same `isLossless` / `name`. The alias keeps the
// probe and resolver code reading in Yingxia's terms.
public typealias MusicCodec = MusicOwnCodec

extension MusicOwnCodec {
    /// AVFoundation seeks in a FLAC stream by its share of the
    /// bytes unless asked for exact timing (Yingxia
    /// `MusicCodec.needsPreciseTiming`, `MusicModels.swift:108-110`,
    /// #2346/#2605). The player uses this when mounting a
    /// probed stream.
    public var needsPreciseTiming: Bool { self == .flac }
}
