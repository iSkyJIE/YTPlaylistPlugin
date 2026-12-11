import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import AlohaCore

// Stream prober (Phase 4): container sniffing is pure — a
// Range read that answers HTML, JSON, or an empty body is not
// audio. The live `verify` (real HTTP) is not tested here: it
// needs the network and would hit YouTube's bot check from a
// datacenter IP.

final class ProberTests: XCTestCase {

    func testSniffMP3FrameSync() {
        // 0xFF 0xFB: MPEG-1 Layer III frame sync.
        XCTAssertEqual(MusicProber.sniff([0xFF, 0xFB, 0x90, 0x00]), .mp3)
    }

    func testSniffADTS() {
        // (1.0.90) Yingxia `Transfer.fileExtension`
        // (`DownloadTransfer.swift:468-496`) splits ADTS AAC
        // (0xFF, 0xF0 & 0xF6) from MPEG (0xFF, 0xE0): ADTS is
        // aac, NOT mp3. 0xF1 and 0xF9 both match the ADTS mask;
        // 0xFB is MPEG (0xFB & 0xF6 == 0xF2) and stays mp3.
        XCTAssertEqual(MusicProber.sniff([0xFF, 0xF1, 0x50, 0x80]), .aac)
        XCTAssertEqual(MusicProber.sniff([0xFF, 0xF9, 0x50, 0x80]), .aac)
    }

    func testSniffMP3ID3() {
        XCTAssertEqual(MusicProber.sniff(Array("ID3".utf8) + [0x04, 0x00, 0x00]), .mp3)
    }

    func testSniffFLAC() {
        XCTAssertEqual(MusicProber.sniff(Array("fLaC".utf8)), .flac)
    }

    func testSniffMP4() {
        let bytes: [UInt8] = [0, 0, 0, 0] + Array("ftyp".utf8)
        XCTAssertEqual(MusicProber.sniff(bytes), .mp4)
    }

    func testSniffOgg() {
        XCTAssertEqual(MusicProber.sniff(Array("OggS".utf8)), .ogg)
    }

    func testSniffWAV() {
        let bytes = Array("RIFF".utf8) + [UInt8](repeating: 0, count: 4) + Array("WAVE".utf8)
        XCTAssertEqual(MusicProber.sniff(bytes), .wav)
    }

    func testSniffRejectsHTMLAndJSON() {
        XCTAssertNil(MusicProber.sniff(Array("<!DO".utf8)))
        XCTAssertNil(MusicProber.sniff(Array("<html".utf8)))
        XCTAssertNil(MusicProber.sniff(Array("{\"er".utf8)))
    }

    func testSniffRejectsShortInput() {
        XCTAssertNil(MusicProber.sniff([]))
        XCTAssertNil(MusicProber.sniff([0xFF]))
    }

    // (1.0.89) Download classification is by content, never by
    // the URL string: a signed address with no ".m3u8" in it
    // whose body IS a playlist must still classify HLS, and an
    // error page whose MIME says so must classify not-media.
    // These call the new classifier, so old code does not
    // compile; the behaviour they pin is the regression (the
    // old code classified by the URL string only and saved
    // playlist text as .m4a). The order is Yingxia
    // `Transfer.prepare` verbatim (playlist, then MIME, then
    // file): `prepare` has no text-head rule and no empty-head
    // rule, so neither does this classifier — the download's
    // recorded probe (1.0.90) is the backstop for those.
    func testClassifyDownloadHeadPlaylistBeatsMime() {
        let playlist = Array("#EXTM3U\n#EXTINF:10,\nhttp://x/y.ts\n".utf8)
        XCTAssertEqual(MusicProber.classifyDownloadHead(Data(playlist), mimeType: "audio/mpeg"), .hls)
        XCTAssertEqual(MusicProber.classifyDownloadHead(Data(playlist), mimeType: nil), .hls)
    }

    func testClassifyDownloadHeadMimeGateBeforeFile() {
        // `prepare`'s MIME gate (:173) runs before the file
        // plan: an ID3 head served as text/html is not-media,
        // not a file. `fileExtension`'s "first bytes win"
        // (:468-496) only decides the EXTENSION of a file
        // `prepare` already accepted — it does not override
        // the MIME gate.
        let head = Array("ID3".utf8) + [0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        XCTAssertEqual(MusicProber.classifyDownloadHead(Data(head), mimeType: "text/html"), .notMedia)
        XCTAssertEqual(MusicProber.classifyDownloadHead(Data(head), mimeType: "audio/mpeg"), .file)
    }

    func testClassifyDownloadHeadRejectsErrorPages() {
        let html = Array("<!DOCTYPE html><html><body>403</body></html>".utf8)
        XCTAssertEqual(MusicProber.classifyDownloadHead(Data(html), mimeType: "text/html"), .notMedia)
        // No text-head rule in `prepare`: with a missing or
        // wrong MIME an error page is saved as a file, and the
        // download's recorded probe refuses it at local play
        // instead (`localSelection`, `MusicDownloads.swift:299-306`).
        XCTAssertEqual(MusicProber.classifyDownloadHead(Data(html), mimeType: nil), .file)
        let json = Array("{\"error\":\"not found\",\"code\":404}".utf8)
        XCTAssertEqual(MusicProber.classifyDownloadHead(Data(json), mimeType: "application/json"), .notMedia)
    }

    func testClassifyDownloadHeadEmptyFallsThroughToFile() {
        // No empty-head rule in `prepare`: an empty answer
        // falls through to `.file`. The download's recorded
        // probe places nothing for an empty file, so an empty
        // download can never fake-play.
        XCTAssertEqual(MusicProber.classifyDownloadHead(Data(), mimeType: "audio/mpeg"), .file)
    }

    func testClassifyDownloadHeadUnknownBinaryIsFile() {
        // Binary the sniffer cannot place, and a MIME that does
        // not condemn it: a file, not an error — the local
        // watchdog is the backstop for it.
        let bytes: [UInt8] = [0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08]
        XCTAssertEqual(MusicProber.classifyDownloadHead(Data(bytes), mimeType: "audio/mpeg"), .file)
    }

    // MARK: - 1.0.103: detailed probe (G2)

    func testDetailedSniffFLAC() {
        // STREAMINFO: 44.1 kHz, 16-bit, 11,862,900 samples
        // (269 s). Bytes: "fLaC", block header (last + type 0,
        // length 34), 10-byte STREAMINFO prefix, then the
        // 8-byte rate/depth/samples field.
        let bytes: [UInt8] = Array("fLaC".utf8)
            + [0x80, 0, 0, 34]
            + [UInt8](repeating: 0, count: 10)
            + [0x0A, 0xC4, 0x42, 0xF0, 0x00, 0xB5, 0x03, 0x74]
        let result = MusicProber.sniff(Data(bytes), totalLength: nil)
        XCTAssertEqual(result?.format.codec, .flac)
        XCTAssertEqual(result?.format.sampleRate, 44100)
        XCTAssertEqual(result?.format.bitDepth, 16)
        XCTAssertEqual(result?.duration ?? 0, 269, accuracy: 0.001)
        XCTAssertTrue(result?.format.isLossless == true)
    }

    func testDetailedSniffWAV() {
        // 44.1 kHz, 16-bit stereo, 1,764,000 bytes of data (10 s).
        var bytes: [UInt8] = Array("RIFF".utf8) + [0, 0, 0, 0] + Array("WAVE".utf8)
        bytes += Array("fmt ".utf8) + [16, 0, 0, 0]
        bytes += [1, 0, 2, 0, 0x44, 0xAC, 0, 0, 0x10, 0xB1, 0x02, 0x00, 4, 0, 16, 0]
        bytes += Array("data".utf8) + [0xA0, 0xEA, 0x1A, 0x00]
        let result = MusicProber.sniff(Data(bytes), totalLength: nil)
        XCTAssertEqual(result?.format.codec, .wav)
        XCTAssertEqual(result?.format.sampleRate, 44100)
        XCTAssertEqual(result?.format.bitDepth, 16)
        XCTAssertEqual(result?.duration ?? 0, 10, accuracy: 0.001)
    }

    func testDetailedSniffOpus() {
        // "OggS" + "OpusHead" (version 1, 2 channels, no
        // pre-skip) + 48 kHz input rate.
        var bytes: [UInt8] = Array("OggS".utf8) + Array("OpusHead".utf8)
        bytes += [1, 2, 0, 0, 0x80, 0xBB, 0, 0]
        let result = MusicProber.sniff(Data(bytes), totalLength: nil)
        XCTAssertEqual(result?.format.codec, .opus)
        XCTAssertEqual(result?.format.sampleRate, 48000)
        XCTAssertNil(result?.duration)
    }

    func testDetailedSniffMP3Xing() {
        // MPEG-1 Layer III, 128 kbps, 44.1 kHz, with a Xing
        // header naming 10,000 frames (261.22 s). The bitrate
        // is not reported when Xing gives the duration.
        var bytes: [UInt8] = [0xFF, 0xFB, 0x90, 0x00] + [UInt8](repeating: 0, count: 28)
        bytes += Array("Xing".utf8) + [0, 0, 0, 1, 0, 0, 0x27, 0x10] + [0, 0, 0, 0]
        let result = MusicProber.sniff(Data(bytes), totalLength: nil)
        XCTAssertEqual(result?.format.codec, .mp3)
        XCTAssertEqual(result?.format.sampleRate, 44100)
        XCTAssertNil(result?.format.bitrate)
        XCTAssertEqual(result?.duration ?? 0, 261.224, accuracy: 0.01)
    }

    func testDetailedSniffMP3CBR() {
        // No Xing header: the duration comes from the file size
        // at a constant bit rate (1,000,000 bytes at 128 kbps
        // is 62.5 s), and the bitrate is reported.
        let bytes: [UInt8] = [0xFF, 0xFB, 0x90, 0x00]
        let result = MusicProber.sniff(Data(bytes), totalLength: 1_000_000)
        XCTAssertEqual(result?.format.codec, .mp3)
        XCTAssertEqual(result?.format.bitrate, 128)
        XCTAssertEqual(result?.duration ?? 0, 62.5, accuracy: 0.001)
    }

    func testDetailedSniffADTS() {
        let bytes: [UInt8] = [0xFF, 0xF1, 0x50, 0x80]
        let result = MusicProber.sniff(Data(bytes), totalLength: nil)
        XCTAssertEqual(result?.format.codec, .aac)
        XCTAssertEqual(result?.format.sampleRate, 44100)
        XCTAssertNil(result?.duration)
    }

    func testDetailedSniffMP4IsUnknownUntilDecoded() {
        // An MP4 box holds AAC or ALAC; the header alone cannot
        // say which — the probe is unsettled (codec unknown)
        // until the decoder (inspector) reports.
        let bytes: [UInt8] = [0, 0, 0, 0] + Array("ftyp".utf8)
        let result = MusicProber.sniff(Data(bytes), totalLength: nil)
        XCTAssertEqual(result?.format.codec, .unknown)
        XCTAssertNil(result?.duration)
    }

    func testCompleteness() {
        XCTAssertEqual(MusicProber.completeness(duration: 269, expected: 269), .complete)
        XCTAssertEqual(MusicProber.completeness(duration: 274, expected: 269), .complete)
        XCTAssertEqual(MusicProber.completeness(duration: 30, expected: 269), .preview)
        XCTAssertEqual(MusicProber.completeness(duration: nil, expected: 269), .unknown)
        XCTAssertEqual(MusicProber.completeness(duration: 269, expected: nil), .unknown)
        XCTAssertEqual(MusicProber.completeness(duration: nil, expected: nil), .unknown)
    }

    func testProbeStreamHLSNeedsNoRead() async throws {
        // (1.0.103, G2 — HLS adaptation) A `.m3u8` address is a
        // playlist by design: the probe returns an unknown-codec
        // probe without fetching anything, so HLS streams still
        // play and rank below complete streams.
        let stream = ResolvedSourceStream(
            url: URL(string: "https://example.com/signed/playlist.m3u8")!, upstream: "vkeys")
        let probe = try await MusicProber.probeStream(stream, expected: 269)
        XCTAssertEqual(probe.format.codec, .unknown)
        XCTAssertNil(probe.duration)
        XCTAssertEqual(probe.completeness, .unknown)
    }

    /// A URLProtocol that answers canned statuses for the probe's
    /// status-mapping tests.
    private final class StubURLProtocol: URLProtocol {
        static var handler: ((URLRequest) -> (HTTPURLResponse, Data))?
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            guard let (response, data) = Self.handler?(request) else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private func stubSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: config)
    }

    private func response(url: URL, status: Int, headers: [String: String]? = nil) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
    }

    func testProbeStreamStatusMapping() async {
        // (1.0.103, G2) 403/404/410 mean the resource is gone;
        // 429 means limited, keeping the Retry-After time.
        let url = URL(string: "https://example.com/a.mp3")!
        let stream = ResolvedSourceStream(url: url, upstream: "vkeys")
        for status in [403, 404, 410] {
            StubURLProtocol.handler = { request in
                (self.response(url: request.url!, status: status), Data())
            }
            do {
                _ = try await MusicProber.probeStream(stream, expected: 269, session: stubSession())
                XCTFail("HTTP \(status) must throw")
            } catch let error as SourceError {
                XCTAssertEqual(error, .noResource, "HTTP \(status)")
            } catch {
                XCTFail("wrong error type for HTTP \(status): \(error)")
            }
        }
        StubURLProtocol.handler = { request in
            (self.response(url: request.url!, status: 429, headers: ["Retry-After": "120"]), Data())
        }
        do {
            _ = try await MusicProber.probeStream(stream, expected: 269, session: stubSession())
            XCTFail("HTTP 429 must throw")
        } catch let error as SourceError {
            if case .rateLimited(let until) = error {
                let wait = until?.timeIntervalSinceNow ?? -1
                XCTAssertGreaterThanOrEqual(wait, 115)
                XCTAssertLessThanOrEqual(wait, 125)
            } else {
                XCTFail("expected rateLimited, got \(error)")
            }
        } catch {
            XCTFail("wrong error type: \(error)")
        }
    }

    func testRetryAfterAndTotalLength() {
        let url = URL(string: "https://example.com/a.mp3")!
        XCTAssertNil(MusicProber.retryAfter(response(url: url, status: 429)))
        let seconds = MusicProber.retryAfter(response(url: url, status: 429, headers: ["Retry-After": "120"]))
        XCTAssertNotNil(seconds)
        XCTAssertGreaterThanOrEqual(seconds?.timeIntervalSinceNow ?? -1, 115)
        XCTAssertLessThanOrEqual(seconds?.timeIntervalSinceNow ?? 999, 125)
        let date = MusicProber.retryAfter(response(url: url, status: 429, headers: ["Retry-After": "Wed, 21 Oct 2026 07:28:00 GMT"]))
        XCTAssertNotNil(date)
        XCTAssertEqual(MusicProber.totalLength(response(url: url, status: 206, headers: ["Content-Range": "bytes 0-1023/5000"])), 5000)
        XCTAssertEqual(MusicProber.totalLength(response(url: url, status: 200, headers: ["Content-Length": "200"])), 200)
        XCTAssertNil(MusicProber.totalLength(response(url: url, status: 206)))
    }
}
