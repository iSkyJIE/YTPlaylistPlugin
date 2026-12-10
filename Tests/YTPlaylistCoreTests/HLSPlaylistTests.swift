import Foundation
import XCTest
@testable import AlohaCore

// HLS caching (1.0.79): playlist localization, variant picking,
// transport-stream sniffing, and the pure-Swift ZIP writer —
// Yingxia `HLS` / `MediaPayload` / `CachedExportWriter.archive`
// (`Sources/TVCore/DownloadTransfer.swift:900-905,1004-1034,1041-1172`,
// `MediaPayload.swift`, `CachedExport.swift:264-284`). These pin the
// new contract (there was no HLS code to fail against); the
// localizer is checked line by line against the upstream algorithm
// instead. The plugin layer's transfer (master following, 4-way part
// downloads, retry) lives in `PlayerViewModel`, which SwiftPM cannot
// build — the device check covers it.

final class HLSPlaylistTests: XCTestCase {

    private let base = URL(string: "https://example.com/music/master.m3u8")!

    // MARK: - isPlaylist

    func testIsPlaylistAcceptsExtM3UWithBOMAndWhitespace() {
        XCTAssertTrue(HLSPlaylist.isPlaylist(Data("#EXTM3U\n#EXT-X-VERSION:3\n".utf8)))
        XCTAssertTrue(HLSPlaylist.isPlaylist(Data("\u{FEFF}#EXTM3U\n".utf8)))
        XCTAssertTrue(HLSPlaylist.isPlaylist(Data("  \n#EXTM3U\n".utf8)))
    }

    func testIsPlaylistRejectsHTMLAndEmpty() {
        XCTAssertFalse(HLSPlaylist.isPlaylist(Data("<html><body>expired</body></html>".utf8)))
        XCTAssertFalse(HLSPlaylist.isPlaylist(Data()))
        XCTAssertFalse(HLSPlaylist.isPlaylist(Data("#EXT-X-VERSION:3\n".utf8)))
    }

    // MARK: - variants

    func testVariantsListsAllAndBestIsHighestBandwidth() {
        let master = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360
        low.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=2400000,RESOLUTION=1280x720
        mid.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080
        https://cdn.example.com/high.m3u8
        """
        let variants = HLSPlaylist.variants(master, baseURL: base)
        XCTAssertEqual(variants.count, 3)
        XCTAssertEqual(variants[0].bandwidth, 800000)
        XCTAssertEqual(variants[0].height, 360)
        XCTAssertEqual(variants[0].url.absoluteString, "https://example.com/music/low.m3u8")
        XCTAssertEqual(variants[2].url.absoluteString, "https://cdn.example.com/high.m3u8")
        let best = variants.max(by: { $0.bandwidth < $1.bandwidth })
        XCTAssertEqual(best?.bandwidth, 5000000)
        XCTAssertEqual(best?.height, 1080)
    }

    func testVariantsMissingBandwidthIsZero() {
        let master = "#EXTM3U\n#EXT-X-STREAM-INF:RESOLUTION=640x360\nlow.m3u8\n"
        let variants = HLSPlaylist.variants(master, baseURL: base)
        XCTAssertEqual(variants.count, 1)
        XCTAssertEqual(variants[0].bandwidth, 0)
    }

    func testVariantsEmptyForMediaPlaylist() {
        let media = "#EXTM3U\n#EXT-X-TARGETDURATION:10\n#EXTINF:10.0,\nseg.ts\n#EXT-X-ENDLIST\n"
        XCTAssertTrue(HLSPlaylist.variants(media, baseURL: base).isEmpty)
    }

    // MARK: - localize

    private var mediaPlaylist: String {
        """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:10
        #EXT-X-MEDIA-SEQUENCE:0
        #EXT-X-KEY:METHOD=AES-128,URI="https://example.com/key.bin",IV=0x1234
        #EXT-X-MAP:URI="init.mp4",BYTERANGE="720@0"
        #EXTINF:10.0,
        https://example.com/seg1.ts
        #EXTINF:10.0,
        #EXT-X-BYTERANGE:1000@5000
        https://example.com/big.ts
        #EXTINF:10.0,
        #EXT-X-BYTERANGE:1000
        https://example.com/big.ts
        #EXTINF:10.0,
        seg4.png
        #EXT-X-ENDLIST
        """
    }

    func testLocalizeRewritesKeysInitSegmentsAndRanges() throws {
        let localized = try HLSPlaylist.localize(mediaPlaylist, baseURL: base)
        // Six files: one key, one init section, four segments.
        XCTAssertEqual(localized.parts.count, 6)
        XCTAssertEqual(localized.parts[0].name, "parts/key-0.key")
        XCTAssertEqual(localized.parts[0].url.absoluteString, "https://example.com/key.bin")
        XCTAssertNil(localized.parts[0].range)
        XCTAssertFalse(localized.parts[0].transportStream)
        XCTAssertEqual(localized.parts[1].name, "parts/init-1.mp4")
        XCTAssertEqual(localized.parts[1].range, 0...719)
        XCTAssertEqual(localized.parts[2].name, "parts/00000.ts")
        XCTAssertEqual(localized.parts[2].url.absoluteString, "https://example.com/seg1.ts")
        XCTAssertNil(localized.parts[2].range)
        XCTAssertTrue(localized.parts[2].transportStream)
        // The two ranges of one URL continue where the last stopped.
        XCTAssertEqual(localized.parts[3].name, "parts/00001.ts")
        XCTAssertEqual(localized.parts[3].range, 5000...5999)
        XCTAssertEqual(localized.parts[4].name, "parts/00002.ts")
        XCTAssertEqual(localized.parts[4].range, 6000...6999)
        // A disguised segment (.png) is MPEG-TS under its real name.
        XCTAssertEqual(localized.parts[5].name, "parts/00003.ts")
        XCTAssertEqual(localized.parts[5].url.absoluteString, "https://example.com/music/seg4.png")
        XCTAssertTrue(localized.parts[5].transportStream)

        // The rewritten playlist names the local files: the key URI
        // is swapped in place, the MAP line keeps only the new URI,
        // and no BYTERANGE line survives — the local file IS the
        // range.
        XCTAssertTrue(localized.text.contains("URI=\"parts/key-0.key\""))
        XCTAssertTrue(localized.text.contains("#EXT-X-MAP:URI=\"parts/init-1.mp4\""))
        XCTAssertFalse(localized.text.contains("BYTERANGE"))
        XCTAssertFalse(localized.text.contains("example.com"))
        XCTAssertTrue(localized.text.contains("parts/00000.ts"))
        XCTAssertTrue(localized.text.contains("parts/00003.ts"))
        XCTAssertTrue(localized.text.hasSuffix("\n"))
    }

    func testLocalizeDedupesSameKey() throws {
        let text = """
        #EXTM3U
        #EXT-X-KEY:METHOD=AES-128,URI="https://example.com/key.bin"
        #EXTINF:10.0,
        a.ts
        #EXT-X-KEY:METHOD=AES-128,URI="https://example.com/key.bin"
        #EXTINF:10.0,
        b.ts
        #EXT-X-ENDLIST
        """
        let localized = try HLSPlaylist.localize(text, baseURL: base)
        let keys = localized.parts.filter { $0.name.hasSuffix(".key") }
        XCTAssertEqual(keys.count, 1)
        XCTAssertEqual(localized.text.components(separatedBy: "parts/key-0.key").count - 1, 2)
    }

    func testLocalizeRejectsLivePlaylist() {
        let text = "#EXTM3U\n#EXT-X-TARGETDURATION:10\n#EXTINF:10.0,\na.ts\n"
        XCTAssertThrowsError(try HLSPlaylist.localize(text, baseURL: base)) { error in
            XCTAssertEqual(error as? HLSError, .live)
        }
    }

    func testLocalizeRejectsSampleAES() {
        let text = """
        #EXTM3U
        #EXT-X-KEY:METHOD=SAMPLE-AES,URI="https://example.com/key.bin"
        #EXTINF:10.0,
        a.ts
        #EXT-X-ENDLIST
        """
        XCTAssertThrowsError(try HLSPlaylist.localize(text, baseURL: base)) { error in
            XCTAssertEqual(error as? HLSError, .protected)
        }
    }

    func testLocalizeRejectsNonHttpSegment() {
        let text = "#EXTM3U\n#EXTINF:10.0,\nftp://example.com/a.ts\n#EXT-X-ENDLIST\n"
        XCTAssertThrowsError(try HLSPlaylist.localize(text, baseURL: base)) { error in
            XCTAssertEqual(error as? HLSError, .protected)
        }
    }

    func testLocalizeRejectsPlaylistWithoutSegments() {
        let text = "#EXTM3U\n#EXT-X-TARGETDURATION:10\n#EXT-X-ENDLIST\n"
        XCTAssertThrowsError(try HLSPlaylist.localize(text, baseURL: base)) { error in
            XCTAssertEqual(error as? HLSError, .notMedia)
        }
    }

    func testLocalizeKeepsMethodNoneKeyLine() throws {
        let text = """
        #EXTM3U
        #EXT-X-KEY:METHOD=NONE
        #EXTINF:10.0,
        a.ts
        #EXT-X-ENDLIST
        """
        let localized = try HLSPlaylist.localize(text, baseURL: base)
        XCTAssertTrue(localized.text.contains("#EXT-X-KEY:METHOD=NONE"))
        XCTAssertEqual(localized.parts.count, 1)
    }

    // MARK: - transportStream

    /// A PNG header, then filler, then five 0x47 sync bytes at
    /// 188-byte intervals: the disguise is stripped to the first
    /// packet.
    func testTransportStreamStripsImagePrefix() {
        var bytes = [UInt8](repeating: 0, count: 940)
        let png: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
        bytes.replaceSubrange(0..<8, with: png)
        for k in 0..<5 { bytes[100 + k * 188] = 0x47 }
        let stripped = HLSPlaylist.transportStream(Data(bytes))
        XCTAssertEqual(stripped.count, 840)
        XCTAssertEqual(stripped.first, 0x47)
        XCTAssertEqual(stripped, Data(bytes.dropFirst(100)))
    }

    func testTransportStreamLeavesRealStreamAlone() {
        var bytes = [UInt8](repeating: 0, count: 940)
        for k in 0..<5 { bytes[k * 188] = 0x47 }
        XCTAssertEqual(HLSPlaylist.transportStream(Data(bytes)), Data(bytes))
    }

    func testTransportStreamLeavesGIFHeaderStreamAlone() {
        // A stream that starts like a GIF header ("G" is the sync
        // byte) is a real stream, not a disguise.
        var bytes = [UInt8](repeating: 0, count: 940)
        bytes.replaceSubrange(0..<4, with: Array("GIF8".utf8))
        for k in 0..<5 { bytes[k * 188] = 0x47 }
        XCTAssertEqual(HLSPlaylist.transportStream(Data(bytes)), Data(bytes))
    }

    func testTransportStreamLeavesPlainImageAlone() {
        var bytes = [UInt8](repeating: 0, count: 940)
        bytes.replaceSubrange(0..<8, with: [137, 80, 78, 71, 13, 10, 26, 10])
        XCTAssertEqual(HLSPlaylist.transportStream(Data(bytes)), Data(bytes))
    }

    // MARK: - ZipArchive

    /// Writes a folder, reads the archive back with a minimal
    /// parser (local headers + end of central directory), and
    /// checks names, bytes and CRCs match.
    func testZipRoundTrip() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("HLSPlaylistTests-zip-\(UUID().uuidString)", isDirectory: true)
        let parts = folder.appendingPathComponent("parts", isDirectory: true)
        try FileManager.default.createDirectory(at: parts, withIntermediateDirectories: true)
        let playlist = Data("#EXTM3U\nparts/00000.ts\n".utf8)
        let segment = Data([0x47, 0x40, 0x00, 0x10, 0xFF, 0xFF])
        try playlist.write(to: folder.appendingPathComponent("index.m3u8"))
        try segment.write(to: parts.appendingPathComponent("00000.ts"))
        let zipURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("HLSPlaylistTests-\(UUID().uuidString).zip")
        try ZipArchive.writeZip(folder: folder, to: zipURL)
        let entries = try readZip(zipURL)
        XCTAssertEqual(entries.map(\.name).sorted(), ["index.m3u8", "parts/00000.ts"])
        let byName = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0) })
        XCTAssertEqual(byName["index.m3u8"]?.data, playlist)
        XCTAssertEqual(byName["parts/00000.ts"]?.data, segment)
        XCTAssertEqual(byName["index.m3u8"]?.crc, ZipArchive.crc32(playlist))
        XCTAssertEqual(byName["parts/00000.ts"]?.crc, ZipArchive.crc32(segment))
        XCTAssertEqual(byName["index.m3u8"]?.method, 0)
    }

    func testZipKnownCRC32() {
        // The CRC-32 of "123456789" is the standard check value.
        XCTAssertEqual(ZipArchive.crc32(Data("123456789".utf8)), 0xCBF4_3926)
    }

    private struct ZipEntry {
        let name: String
        let method: UInt16
        let crc: UInt32
        let data: Data
    }

    /// Minimal stored-entry reader: walks the local file headers
    /// and checks the end-of-central-directory count.
    private func readZip(_ url: URL) throws -> [ZipEntry] {
        let bytes = [UInt8](try Data(contentsOf: url))
        var entries: [ZipEntry] = []
        var offset = 0
        func u16(_ at: Int) -> UInt16 { UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8 }
        func u32(_ at: Int) -> UInt32 {
            UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
        }
        while offset + 30 <= bytes.count, u32(offset) == 0x0403_4b50 {
            let nameLength = Int(u16(offset + 26))
            let extraLength = Int(u16(offset + 28))
            let size = Int(u32(offset + 18))
            let nameStart = offset + 30
            let dataStart = nameStart + nameLength + extraLength
            let name = String(bytes: bytes[nameStart..<(nameStart + nameLength)], encoding: .utf8) ?? ""
            entries.append(ZipEntry(
                name: name,
                method: u16(offset + 8),
                crc: u32(offset + 14),
                data: Data(bytes[dataStart..<(dataStart + size)])))
            offset = dataStart + size
        }
        // End of central directory: the last 22 bytes.
        let end = bytes.count - 22
        XCTAssertEqual(u32(end), 0x0605_4b50)
        XCTAssertEqual(Int(u16(end + 10)), entries.count)
        return entries
    }
}
