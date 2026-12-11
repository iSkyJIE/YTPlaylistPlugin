import AVFoundation
import CoreMedia

// MARK: - Platform decoder inspector (Yingxia `AVFoundationMusicInspector`, adapted)
//
// The platform decoder's view of a stream: whether it can play it,
// its codec, sample rate, bit depth (for FLAC and ALAC, from the
// format flags) and duration. The prober calls this when the file
// header leaves the codec or the duration open — MP4 holds AAC or
// ALAC and only the decoder tells which, so a QQ `.m4a` address
// needs it. Yingxia (`Sources/TVCore/MusicResolution.swift:185-225`,
// HEAD 1e1ac37), ported verbatim; the only difference is the error
// type (`SourceError`, this plugin's taxonomy).
//
// This file is iOS-only (AVFoundation): it lives in the plugin
// target, never in Core, so Linux builds and tests never see it.
// With no inspector the probe is header-only, exactly as Yingxia's
// is when its inspector is nil.

enum MusicProbeInspector {
    @Sendable static func inspect(_ stream: ResolvedSourceStream) async throws -> MusicProbeResult {
        let asset = AVURLAsset(url: stream.url, options: stream.headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": stream.headers])
        guard try await asset.load(.isPlayable) else { throw SourceError.unsupportedFormat("not playable here") }
        let duration = try await asset.load(.duration)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first,
              let description = try await track.load(.formatDescriptions).first else {
            throw SourceError.unsupportedFormat("no audio track")
        }
        let basic = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee
        let codec: MusicCodec, depth: Int?
        switch CMFormatDescriptionGetMediaSubType(description) {
        case kAudioFormatFLAC: codec = .flac; depth = basic.flatMap { losslessDepth($0.mFormatFlags) }
        case kAudioFormatAppleLossless: codec = .alac; depth = basic.flatMap { losslessDepth($0.mFormatFlags) }
        case kAudioFormatLinearPCM: codec = .wav; depth = basic.map { Int($0.mBitsPerChannel) }
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2, kAudioFormatMPEG4AAC_LD: codec = .aac; depth = nil
        case kAudioFormatMPEGLayer3: codec = .mp3; depth = nil
        case kAudioFormatOpus: codec = .opus; depth = nil
        default: codec = .unknown; depth = nil
        }
        let rate = basic.map { Int($0.mSampleRate) }.flatMap { $0 > 0 ? $0 : nil }
        let seconds = duration.seconds.isFinite && duration.seconds > 0 ? duration.seconds : nil
        return MusicProbeResult(format: MusicAudioFormat(codec: codec, sampleRate: rate, bitDepth: depth), duration: seconds, evidence: [.decoder])
    }

    /// `kAppleLosslessFormatFlag_16BitSourceData` and its siblings,
    /// which FLAC descriptions share.
    static func losslessDepth(_ flags: AudioFormatFlags) -> Int? {
        switch flags {
        case 1: 16
        case 2: 20
        case 3: 24
        case 4: 32
        default: nil
        }
    }
}
