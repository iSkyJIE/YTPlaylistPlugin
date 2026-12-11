import AVFoundation
import Foundation

// MARK: - Levelling: reading a song's own loudness (1.0.106)
//
// The AVFoundation half of Yingxia `MusicLevelling.swift`
// (`Sources/TVCore/MusicLevelling.swift:62-121`, HEAD 1e1ac37):
// an asset's ReplayGain tags, and measuring a whole local file
// by decoding it. Split into the plugin layer so the core
// levelling rules stay Linux-testable (see `MusicLevelling.swift`
// in the core); the code itself is Yingxia's.

extension MusicLevelling {
    /// Reads the ReplayGain tags of `asset`, if any.
    public static func replayGain(of asset: AVAsset) async -> (gain: Double, peak: Double?)? {
        guard let formats = try? await asset.load(.availableMetadataFormats) else { return nil }
        var items: [(key: String, value: String)] = []
        for format in formats {
            guard let metadata = try? await asset.loadMetadata(for: format) else { continue }
            for item in metadata {
                let key = (item.key as? String) ?? item.identifier?.rawValue ?? ""
                guard key.uppercased().contains("REPLAYGAIN"), let value = try? await item.load(.stringValue) else { continue }
                items.append((key, value))
            }
        }
        return replayGain(in: items)
    }

    /// Measures a whole local file (a downloaded song) by decoding it, off the main thread. A few hundred ms for a song.
    public static func measure(file url: URL) async -> MusicLoudnessMeasure? {
        await Task.detached(priority: .utility) { () -> MusicLoudnessMeasure? in
            let asset = AVURLAsset(url: url)
            guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
                  let reader = try? AVAssetReader(asset: asset) else { return nil }
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
            ])
            guard reader.canAdd(output) else { return nil }
            reader.add(output)
            guard reader.startReading(), let meter = MusicLoudnessMeter() else { return nil }
            var prepared = false
            while !Task.isCancelled, let sample = output.copyNextSampleBuffer() {
                if !prepared, let description = CMSampleBufferGetFormatDescription(sample),
                   let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee {
                    meter.prepare(rate: format.mSampleRate, channels: Int(format.mChannelsPerFrame))
                    prepared = true
                }
                guard prepared else { continue }
                MusicAudioBuffers.withList(sample) { list, frames in meter.add(list, frames: frames) }
            }
            return reader.status == .completed ? meter.measure : nil
        }.value
    }
}

/// Reads a sample buffer's audio as an AudioBufferList.
enum MusicAudioBuffers {
    static func withList(_ sample: CMSampleBuffer, _ body: (UnsafeMutablePointer<AudioBufferList>, Int) -> Void) {
        let frames = CMSampleBufferGetNumSamples(sample)
        guard frames > 0 else { return }
        var size = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sample, bufferListSizeNeededOut: &size, bufferListOut: nil,
                                                                bufferListSize: 0, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
                                                                flags: 0, blockBufferOut: nil)
        guard size > 0 else { return }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { raw.deallocate() }
        let list = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        var block: CMBlockBuffer?
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sample, bufferListSizeNeededOut: nil, bufferListOut: list,
                                                                      bufferListSize: size, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
                                                                      flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
                                                                      blockBufferOut: &block) == noErr else { return }
        body(list, frames)
        _ = block
    }
}

